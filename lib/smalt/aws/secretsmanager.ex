defmodule Smalt.AWS.SecretsManager do
  @moduledoc """
  Secrets Manager core (AS3). Versions carry stage labels; PutSecretValue moves
  AWSCURRENT to the new version and demotes the prior holder to AWSPREVIOUS.
  Delete is soft (recovery window, RestoreSecret undoes) unless
  ForceDeleteWithoutRecovery. Pure functions over a state map.

  State is owned by a GenServer that does no request-driven work: `call/3`
  snapshots the state, runs the pure operation in the CALLER process, and
  commits the result with a version check (optimistic CAS, bounded retry).
  When persistence is on the committed state is written to a `:dets` file and
  synced before the commit is acknowledged, so a crash + supervised restart
  reloads every acknowledged secret. Persistence is on when `:dir` is given
  or the server is `Smalt.AWS.SecretsManager.Default` (dir `tmp/dets`);
  other unnamed-dir instances (tests) are memory-only.
  """
  use GenServer
  @acct "000000000000"
  @ops [:create, :put_value, :get_value, :describe, :delete, :restore, :list]
  @max_retries 50
  @default_dir "tmp/dets"

  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, Keyword.put(opts, :name, name), name: name)
  end

  def child_spec(opts), do: %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}}

  @doc "Runs op `fun` (one of the public pure ops) against the current state and commits."
  def call(s, fun, args) when fun in @ops, do: attempt(s, fun, args, @max_retries)

  defp attempt(_s, _fun, _args, 0), do: {:error, "InternalFailure", "state contention, retry"}

  defp attempt(s, fun, args, left) do
    {vsn, st} = GenServer.call(s, :snapshot)
    {reply, st2} = apply(__MODULE__, fun, [st | args])

    cond do
      st2 == st -> reply
      GenServer.call(s, {:commit, vsn, st2}) == :ok -> reply
      true -> attempt(s, fun, args, left - 1)
    end
  end

  @impl true
  def init(opts) do
    name = Keyword.fetch!(opts, :name)
    dir = Keyword.get(opts, :dir) || if(name == __MODULE__.Default, do: @default_dir)

    case dir do
      nil ->
        {:ok, %{vsn: 0, st: %{}, dets: nil}}

      dir ->
        File.mkdir_p!(dir)
        tab = :"#{name}_secrets_dets"
        file = dir |> Path.join("secretsmanager_#{name}.dets") |> String.to_charlist()
        {:ok, ^tab} = :dets.open_file(tab, file: file, type: :set, repair: true)

        st =
          case :dets.lookup(tab, :state) do
            [{:state, saved}] -> saved
            [] -> %{}
          end

        {:ok, %{vsn: 0, st: st, dets: tab}}
    end
  end

  @impl true
  def handle_call(:snapshot, _from, s), do: {:reply, {s.vsn, s.st}, s}

  def handle_call({:commit, vsn, st2}, _from, %{vsn: vsn} = s) do
    if s.dets do
      :ok = :dets.insert(s.dets, {:state, st2})
      :ok = :dets.sync(s.dets)
    end

    {:reply, :ok, %{s | vsn: vsn + 1, st: st2}}
  end

  def handle_call({:commit, _stale, _st2}, _from, s), do: {:reply, :conflict, s}

  def create(st, region, p) do
    name = p["Name"]
    cond do
      not is_binary(name) or String.trim(name) == "" -> {{:error, "InvalidParameterException", "Name required"}, st}
      match?(%{^name => %{deleted: nil}}, st) -> {{:error, "ResourceExistsException", "The operation failed because the secret #{name} already exists."}, st}
      match?(%{^name => _}, st) -> {{:error, "InvalidRequestException", "You can't create this secret because a secret with this name is already scheduled for deletion."}, st}
      true ->
        arn = "arn:aws:secretsmanager:#{region}:#{@acct}:secret:#{name}-#{suffix()}"
        sec = %{arn: arn, name: name, description: p["Description"], versions: %{}, deleted: nil, created: now()}
        {sec, vid} = put_version(sec, p, p["ClientRequestToken"])
        {{:ok, %{"ARN" => arn, "Name" => name, "VersionId" => vid}}, Map.put(st, name, sec)}
    end
  end

  def put_value(st, p) do
    with {:ok, sec} <- fetch(st, p["SecretId"]) do
      {sec2, vid} = put_version(sec, p, p["ClientRequestToken"])
      {{:ok, %{"ARN" => sec.arn, "Name" => sec.name, "VersionId" => vid, "VersionStages" => sec2.versions[vid].stages}}, Map.put(st, sec.name, sec2)}
    else
      e -> {e, st}
    end
  end

  def get_value(st, p) do
    with {:ok, sec} <- fetch(st, p["SecretId"]),
         :ok <- if(sec.deleted, do: {:error, "InvalidRequestException", "You can't perform this operation on the secret because it was marked for deletion."}, else: :ok),
         {:ok, vid, v} <- pick(sec, p["VersionId"], p["VersionStage"] || "AWSCURRENT") do
      base = %{"ARN" => sec.arn, "Name" => sec.name, "VersionId" => vid, "VersionStages" => v.stages, "CreatedDate" => v.created}
      {{:ok, Map.merge(base, v.value)}, st}
    else
      e -> {e, st}
    end
  end

  def describe(st, p) do
    case fetch(st, p["SecretId"]) do
      {:ok, sec} ->
        vs = Map.new(sec.versions, fn {id, v} -> {id, v.stages} end)
        d = %{"ARN" => sec.arn, "Name" => sec.name, "Description" => sec.description, "VersionIdsToStages" => vs, "CreatedDate" => sec.created}
        d = if sec.deleted, do: Map.put(d, "DeletedDate", sec.deleted), else: d
        {{:ok, d}, st}
      e -> {e, st}
    end
  end

  def delete(st, p) do
    with {:ok, sec} <- fetch(st, p["SecretId"]) do
      ts = now()
      res = %{"ARN" => sec.arn, "Name" => sec.name, "DeletionDate" => ts}
      if p["ForceDeleteWithoutRecovery"] == true, do: {{:ok, res}, Map.delete(st, sec.name)}, else: {{:ok, res}, Map.put(st, sec.name, %{sec | deleted: ts})}
    else
      e -> {e, st}
    end
  end

  def restore(st, p) do
    with {:ok, sec} <- fetch(st, p["SecretId"]) do
      {{:ok, %{"ARN" => sec.arn, "Name" => sec.name}}, Map.put(st, sec.name, %{sec | deleted: nil})}
    else
      e -> {e, st}
    end
  end

  def list(st, _p) do
    {{:ok, %{"SecretList" => for({_, s} <- Enum.sort(st), is_nil(s.deleted), do: %{"ARN" => s.arn, "Name" => s.name})}}, st}
  end

  defp fetch(_st, id) when not is_binary(id) or id == "" do
    {:error, "InvalidParameterException", "SecretId required"}
  end

  defp fetch(st, id) do
    found = Map.get(st, id) || Enum.find_value(st, fn {_, s} -> if s.arn == id, do: s end)
    if found, do: {:ok, found}, else: {:error, "ResourceNotFoundException", "Secrets Manager can't find the specified secret."}
  end

  defp put_version(sec, p, token) do
    vid = if is_binary(token) and token != "", do: token, else: uuid()

    value =
      cond do
        is_binary(p["SecretString"]) -> %{"SecretString" => p["SecretString"]}
        is_binary(p["SecretBinary"]) -> %{"SecretBinary" => p["SecretBinary"]}
        true -> %{}
      end
    # prior AWSCURRENT holder becomes AWSPREVIOUS; any older AWSPREVIOUS label drops
    versions =
      Map.new(sec.versions, fn {id, v} ->
        rest = v.stages -- ["AWSCURRENT", "AWSPREVIOUS"]
        stages = if "AWSCURRENT" in v.stages and id != vid, do: ["AWSPREVIOUS" | rest], else: rest
        {id, %{v | stages: stages}}
      end)

    {%{sec | versions: Map.put(versions, vid, %{value: value, stages: ["AWSCURRENT"], created: now()})}, vid}
  end

  defp pick(sec, vid, _stage) when is_binary(vid) do
    case sec.versions do
      %{^vid => v} -> {:ok, vid, v}
      _ -> {:error, "ResourceNotFoundException", "Secrets Manager can't find the specified secret value for VersionId: #{vid}"}
    end
  end

  defp pick(sec, _, stage) when is_binary(stage) do
    case Enum.find(sec.versions, fn {_, v} -> stage in v.stages end) do
      {id, v} -> {:ok, id, v}
      nil -> {:error, "ResourceNotFoundException", "Secrets Manager can't find the specified secret value for VersionStage: #{stage}"}
    end
  end

  defp pick(_sec, _, _stage) do
    {:error, "InvalidParameterException", "VersionStage must be a string"}
  end

  defp now, do: System.system_time(:millisecond) / 1000
  defp suffix, do: :crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower)
  defp uuid do
    <<a::32, b::16, c::16, d::16, e::48>> = :crypto.strong_rand_bytes(16)
    :io_lib.format("~8.16.0b-~4.16.0b-4~3.16.0b-~4.16.0b-~12.16.0b", [a, b, Bitwise.band(c, 0x0FFF), Bitwise.bor(Bitwise.band(d, 0x3FFF), 0x8000), e]) |> IO.iodata_to_binary()
  end
end
