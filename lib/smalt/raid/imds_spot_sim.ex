defmodule Smalt.Raid.ImdsSpotSim do
  @moduledoc """
  Deterministic, pure simulator of the AWS IMDSv2 spot-interruption surface.

  State is a plain map threaded through `handle/5`; the clock is always an argument
  (`now_ms`), never read from the wall clock, and nothing sleeps. A thin transport (a Plug
  or test harness) maps a request onto `handle/5` and writes back the returned response.

  Surface:

    * `PUT /latest/api/token` requires header `X-aws-ec2-metadata-token-ttl-seconds`
      (integer 1..21600) and answers 200 with a token body; missing/invalid TTL is 400.
    * `GET /latest/meta-data/spot/instance-action` requires a live token in header
      `X-aws-ec2-metadata-token` (else 401), then answers 404 until `trigger_interruption/3`
      is called, and 200 with `{"action":"terminate","time":"<iso8601>"}` afterwards.

  Header names are matched case-insensitively. Unknown paths answer 404, wrong methods 405.
  No input raises; every refusal is a typed response map.

  ## Examples

      iex> alias Smalt.Raid.ImdsSpotSim, as: Sim
      iex> s = Sim.new()
      iex> {%{status: 400}, s} = Sim.handle(s, "PUT", "/latest/api/token", [], 0)
      iex> {%{status: 401}, s} = Sim.handle(s, "GET", "/latest/meta-data/spot/instance-action", [], 0)
      iex> {%{status: 200, body: tok}, s} =
      ...>   Sim.handle(s, "PUT", "/latest/api/token", [{"x-aws-ec2-metadata-token-ttl-seconds", "60"}], 0)
      iex> h = [{"X-aws-ec2-metadata-token", tok}]
      iex> {%{status: 404}, s} = Sim.handle(s, "GET", "/latest/meta-data/spot/instance-action", h, 1)
      iex> s = Sim.trigger_interruption(s, 1_700_000_000_000, 120_000)
      iex> {%{status: 200, body: body}, _s} =
      ...>   Sim.handle(s, "GET", "/latest/meta-data/spot/instance-action", h, 1)
      iex> body
      ~s({"action":"terminate","time":"2023-11-14T22:15:20Z"})

  A token expires after its TTL (`now_ms` is caller-supplied):

      iex> alias Smalt.Raid.ImdsSpotSim, as: Sim
      iex> s = Sim.new()
      iex> {%{body: tok}, s} =
      ...>   Sim.handle(s, "PUT", "/latest/api/token", [{"X-aws-ec2-metadata-token-ttl-seconds", "1"}], 0)
      iex> {r, _} = Sim.handle(s, "GET", "/latest/meta-data/spot/instance-action", [{"x-aws-ec2-metadata-token", tok}], 1_000)
      iex> r.status
      401
  """

  @token_path "/latest/api/token"
  @action_path "/latest/meta-data/spot/instance-action"
  @ttl_header "x-aws-ec2-metadata-token-ttl-seconds"
  @token_header "x-aws-ec2-metadata-token"
  @max_ttl_s 21_600

  @type headers :: [{String.t(), String.t()}]
  @type response :: %{status: 200 | 400 | 401 | 404 | 405, body: String.t(), headers: headers()}
  @type t :: %{
          seq: non_neg_integer(),
          tokens: %{String.t() => integer()},
          interruption: nil | %{time_ms: integer()}
        }

  @doc "Fresh simulator state: no tokens, no interruption."
  @spec new() :: t()
  def new, do: %{seq: 0, tokens: %{}, interruption: nil}

  @doc """
  Schedules the interruption notice: the instance-action `time` becomes
  `now_ms + notice_ms`. The notice is visible to token-bearing GETs from this call on.
  Returns the state unchanged for non-integer arguments.
  """
  @spec trigger_interruption(t(), integer(), integer()) :: t()
  def trigger_interruption(state, now_ms, notice_ms)
      when is_map(state) and is_integer(now_ms) and is_integer(notice_ms) and notice_ms >= 0,
      do: %{state | interruption: %{time_ms: now_ms + notice_ms}}

  def trigger_interruption(state, _now_ms, _notice_ms), do: state

  @doc "Clears a pending interruption notice (the instance-action answers 404 again)."
  @spec clear_interruption(t()) :: t()
  def clear_interruption(state), do: %{state | interruption: nil}

  @doc """
  Handles one request. Returns `{response, new_state}`; the state only changes when a token
  is minted. `now_ms` is the caller's clock in milliseconds.
  """
  @spec handle(t(), term(), term(), term(), term()) :: {response(), t()}
  def handle(state, method, path, headers, now_ms)
      when is_map(state) and is_binary(method) and is_binary(path) and is_list(headers) and
             is_integer(now_ms) do
    route(state, String.upcase(method), path, normalize(headers), now_ms)
  end

  def handle(state, _method, _path, _headers, _now_ms), do: {resp(400, "bad request"), state}

  defp route(state, "PUT", @token_path, hs, now_ms) do
    case parse_ttl(Map.get(hs, @ttl_header)) do
      {:ok, ttl_s} ->
        seq = state.seq + 1
        tok = "AQ" <> Base.url_encode64(:crypto.hash(:sha256, <<seq::64>>), padding: false)
        tokens = Map.put(state.tokens, tok, now_ms + ttl_s * 1_000)
        {resp(200, tok, [{"x-aws-ec2-metadata-token-ttl-seconds", Integer.to_string(ttl_s)}]),
         %{state | seq: seq, tokens: tokens}}

      :error ->
        {resp(400, "missing or invalid token ttl"), state}
    end
  end

  defp route(state, _m, @token_path, _hs, _now), do: {resp(405, "method not allowed"), state}

  defp route(state, "GET", @action_path, hs, now_ms) do
    cond do
      not valid_token?(state, Map.get(hs, @token_header), now_ms) ->
        {resp(401, "unauthorized"), state}

      state.interruption == nil ->
        {resp(404, "not found"), state}

      true ->
        {resp(200, action_body(state.interruption.time_ms), [{"content-type", "application/json"}]), state}
    end
  end

  defp route(state, _m, @action_path, _hs, _now), do: {resp(405, "method not allowed"), state}
  defp route(state, _m, _p, _hs, _now), do: {resp(404, "not found"), state}

  defp valid_token?(%{tokens: tokens}, tok, now_ms) when is_binary(tok) do
    case tokens do
      %{^tok => expires_ms} -> now_ms < expires_ms
      _ -> false
    end
  end

  defp valid_token?(_state, _tok, _now), do: false

  defp parse_ttl(v) when is_binary(v) do
    case Integer.parse(String.trim(v)) do
      {n, ""} when n >= 1 and n <= @max_ttl_s -> {:ok, n}
      _ -> :error
    end
  end

  defp parse_ttl(_), do: :error

  defp action_body(time_ms) do
    iso =
      case DateTime.from_unix(div(time_ms, 1_000), :second) do
        {:ok, dt} -> DateTime.to_iso8601(dt)
        {:error, _} -> "1970-01-01T00:00:00Z"
      end

    ~s({"action":"terminate","time":"#{iso}"})
  end

  defp normalize(headers) do
    for {k, v} <- headers, is_binary(k), is_binary(v), into: %{}, do: {String.downcase(k), v}
  end

  defp resp(status, body, headers \\ []), do: %{status: status, body: body, headers: headers}
end
