# T07 (v26.10.29, L07) — hoisted verbatim from Smalt.EgressRouter
# (docs/jira/v26.10.29/tickets/T07-egress-router-split.md): the embedded
# `defmodule Peers` moves to its own file. Module name is UNCHANGED
# (`Smalt.EgressRouter.Peers`) — the armstrong idiom court
# (test/internal/armstrong_idiom_court_test.exs) and the KD-124 crash-face
# court (test/integration/namespace_put_test.exs) pin the module by name, and
# lib/smalt/arm_gateway/plug/resource_providers.ex calls
# Smalt.EgressRouter.Peers.emit_resource_write_success/2 directly. Bodies,
# attrs, docs and specs are byte-identical to the pre-hoist embedded module.
defmodule Smalt.EgressRouter.Peers do
  @moduledoc """
  AZB-10 cross-plane wiring primitives (loopback-only, zero egress):

  - `resolve/1` — config-driven peer endpoints (`config :smalt, :peers`,
    sourced from `config/env/az_prod_*.exs`). No in-process short-circuit:
    callers always reach peers over the wire at the resolved endpoint.
  - `guard/1` — egress guard: any non-loopback / non-peer outbound endpoint
    is refused typed with `R_missing_authority`, counted, and instrumented
    (`[:smalt, :egress, :refused]` telemetry, metadata carries the reason).
  - `refused_connects/0` — suite-level counter of refused non-loopback
    connects (the Accept gate reads a delta of 0 over the cross-plane wire
    legs).
  - `emit_resource_write_success/2` — control-plane resource PUT emits the
    Event Grid `Microsoft.Resources.ResourceWriteSuccess` event to the
    integration plane (Event Grid topic fan-out + Service Bus bridge
    enqueue). Never raises into the PUT response path.

  Same-node peers are reached over real sockets (wire fidelity, AZB-10
  falsifier: an in-process resolution is a defect). Emission helpers live
  here so the control-plane router carries a single call site.
  """

  require Logger

  @loopback_hosts ~w(127.0.0.1 localhost ::1)
  @counter_table :smalt_egress_guard
  @sb_bridge_queue "resourcewritesuccess"

  # -- peer resolution ---------------------------------------------------------

  @doc "Config-driven peer endpoint for `plane` (nil when unconfigured)."
  @spec resolve(atom()) :: String.t() | nil
  def resolve(plane) when is_atom(plane) do
    case Application.get_env(:smalt, :peers) do
      kw when is_list(kw) -> Keyword.get(kw, plane)
      _other -> nil
    end
  end

  # -- egress guard ------------------------------------------------------------

  @doc """
  Egress guard for an outbound endpoint URL. Loopback hosts and endpoints
  matching a configured peer prefix are allowed (:ok); any other host is
  refused typed (`{:refused, :R_missing_authority}`), counted, and
  instrumented. Fail-closed: an unparseable URL refuses.
  """
  @spec guard(String.t()) :: :ok | {:refused, :R_missing_authority}
  def guard(url) when is_binary(url) do
    uri = safe_parse(url)
    host = uri && uri.host

    cond do
      is_nil(host) ->
        refuse(url, nil)

      is_binary(uri.userinfo) ->
        refuse(url, host)

      authority_residue?(url, uri) ->
        refuse(url, host)

      loopback?(host) or peer_endpoint?(uri) ->
        :ok

      true ->
        refuse(url, host)
    end
  end

  @doc "Count of refused non-loopback outbound connects (monotone)."
  @spec refused_connects :: non_neg_integer()
  def refused_connects do
    ensure_table()

    case :ets.lookup(@counter_table, :refused) do
      [{:refused, n}] -> n
      [] -> 0
    end
  end

  defp refuse(url, host) do
    ensure_table()
    :ets.update_counter(@counter_table, :refused, {2, 1}, {:refused, 0})

    :telemetry.execute(
      [:smalt, :egress, :refused],
      %{count: 1},
      %{host: host, url: url, reason: :R_missing_authority}
    )

    {:refused, :R_missing_authority}
  end

  defp safe_parse(url) do
    URI.parse(url)
  rescue
    ArgumentError ->
      nil

    e ->
      Logger.warning("egress peers safe_parse failed unexpectedly: #{inspect(e.__struct__)}")
      nil
  end

  # Raw-authority roundtrip (spoof defense): URI.parse silently drops
  # authority residue after a numeric port ("peer:80.evil.com" parses as
  # host "peer", port 80 — indistinguishable post-parse from the legit
  # peer URL), so the guard validates the RAW authority shape: the
  # substring between "://" and the first of /?# must be exactly
  # host[:port]; any divergence is residue and refuses.
  defp authority_residue?(url, %URI{scheme: scheme, host: host, port: port}) do
    case raw_authority(url) do
      nil ->
        false

      raw ->
        {raw_host, raw_port} = split_authority(raw)
        raw_host != host_token(host) or bad_port?(raw_port, port, scheme)
    end
  end

  defp raw_authority(url) do
    case :binary.split(url, "://") do
      [_, rest] -> List.first(String.split(rest, ["/", "?", "#"], parts: 2))
      _ -> nil
    end
  end

  # "host[:port]" split that keeps IPv6 literals ("[::1]:8080") intact.
  defp split_authority(raw) do
    if String.starts_with?(raw, "[") do
      case :binary.split(raw, "]") do
        ["[" <> h, ":" <> p] -> {"[" <> h <> "]", p}
        ["[" <> h, ""] -> {"[" <> h <> "]", :no_port}
        _ -> {raw, :no_port}
      end
    else
      case :binary.split(raw, ":") do
        [h] -> {h, :no_port}
        [h, p] -> {h, p}
      end
    end
  end

  defp host_token(host) when is_binary(host) do
    if String.contains?(host, ":") do
      "[" <> host <> "]"
    else
      host
    end
  end

  defp host_token(host), do: host

  # A present raw port token must be bare digits exactly equal to the
  # parsed port. A portless URL makes no port claim (URI.parse
  # synthesizes the scheme default, so :no_port never compares).
  # "4000.evil.com" leaves a parse remainder; an empty token parses to
  # :error; anything else is residue.
  defp bad_port?(:no_port, _port, _scheme), do: false

  defp bad_port?(p, port, scheme) do
    case Integer.parse(p) do
      {n, ""} -> n != effective_port(port, scheme)
      _ -> true
    end
  end

  defp effective_port(nil, scheme) when is_binary(scheme), do: URI.default_port(scheme)
  defp effective_port(nil, _scheme), do: 0
  defp effective_port(port, _scheme), do: port

  defp loopback?(host) do
    host = String.downcase(host)

    host in @loopback_hosts or
      match?({:ok, {127, _, _, _}}, :inet.parse_ipv4strict_address(String.to_charlist(host)))
  end

  defp norm(%URI{scheme: s, host: h, port: p}) when is_binary(s) and is_binary(h),
    do: {String.downcase(s), String.downcase(h), p}

  defp norm(_), do: nil

  # Path-boundary match: an endpoint with no path (or "/") covers every path;
  # otherwise the target must equal the endpoint path or extend it at a "/".
  defp path_within?(_target, ep) when ep in [nil, "", "/"], do: true

  defp path_within?(target, ep) do
    with {:ok, base} <- path_segments(ep),
         {:ok, t} <- path_segments(target || "") do
      List.starts_with?(t, base)
    else
      :error -> false
    end
  end

  # Segment-wise, percent-decoded path split. Refuses (:error) any "." / ".."
  # segment (raw or encoded), undecodable escapes, decoded "/" or "\\" inside a
  # segment, and empty segments ("//"). One trailing "/" is allowed.
  defp path_segments(path) do
    # Exactly ONE leading slash is stripped: trim_leading collapses "//api/x"
    # to ["api", "x"], bypassing the empty-segment defense below.
    segs = path |> String.replace_prefix("/", "") |> String.split("/")
    segs = if List.last(segs) == "", do: Enum.drop(segs, -1), else: segs

    segs
    |> Enum.reduce_while([], fn seg, acc ->
      case decode_segment(seg) do
        {:ok, d} -> {:cont, [d | acc]}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      :error -> :error
      acc -> {:ok, Enum.reverse(acc)}
    end
  end

  defp decode_segment(""), do: :error

  defp decode_segment(seg) do
    d = URI.decode(seg)

    # URI.decode is lenient ("%zz" decodes to "%zz" — no ArgumentError), so
    # any surviving "%" is invalid-escape residue and refuses.
    if d in [".", ".."] or String.contains?(d, ["/", "\\", "%"]), do: :error, else: {:ok, d}
  rescue
    ArgumentError -> :error
  end

  defp peer_endpoint?(%URI{} = uri) do
    target = norm(uri)

    case Application.get_env(:smalt, :peers) do
      kw when is_list(kw) and not is_nil(target) ->
        Enum.any?(kw, fn
          {plane, ep} when plane != :self and is_binary(ep) ->
            ep_uri = safe_parse(ep)
            norm(ep_uri) == target and path_within?(uri.path, ep_uri.path)

          _ ->
            false
        end)

      _ ->
        false
    end
  end

  defp ensure_table do
    if :ets.info(@counter_table) == :undefined do
      # Named public table; races on first-touch are benign when another
      # caller creates the same table first (ArgumentError), while other
      # failures are logged instead of swallowed.
      heir =
        case Process.whereis(:init) do
          pid when is_pid(pid) -> [{:heir, pid, []}]
          nil -> []
        end

      opts = [:named_table, :public, :set, write_concurrency: true] ++ heir

      try do
        :ets.new(@counter_table, opts)
        :ets.insert(@counter_table, {:refused, 0})
      rescue
        ArgumentError ->
          if :ets.info(@counter_table) == :undefined do
            Logger.warning(
              "egress guard ETS table #{@counter_table} creation failed with ArgumentError"
            )
          end

          :ok
      catch
        kind, reason ->
          Logger.warning(
            "egress guard ETS table setup failed: #{kind} #{inspect(reason_class(reason))}"
          )

          :ok
      end
    end
  end

  # -- control-plane resource-write emission ----------------------------------

  @doc """
  Emits the Event Grid `Microsoft.Resources.ResourceWriteSuccess` event for a
  successful control-plane resource PUT: fan-out on the Event Grid topic
  `resources` to every subscriber (integration-plane bridge), plus a Service
  Bus bridge enqueue on queue `#{@sb_bridge_queue}` (the integration plane's
  AMQP surface). Never raises into the PUT response path.
  """
  @spec emit_resource_write_success(map(), map()) :: :ok
  def emit_resource_write_success(record, meta) when is_map(record) and is_map(meta) do
    event = build_event(record, meta)

    # Event Grid fan-out (integration plane subscribers get redelivery
    # semantics from the engine itself).
    try do
      Smalt.Messaging.EventGrid.publish("resources", event)
    catch
      kind, reason ->
        Logger.warning(
          "egress resource-write EventGrid publish failed: #{kind} #{inspect(reason_class(reason))}"
        )

        :ok
    end

    # Service Bus bridge: the event body enqueued on the integration plane's
    # queue so an AMQP/QueueStore subscriber receives ResourceWriteSuccess.
    try do
      Smalt.Amqp.QueueStore.enqueue(@sb_bridge_queue, Jason.encode!(event))
    catch
      kind, reason ->
        Logger.warning(
          "egress resource-write QueueStore enqueue failed: #{kind} #{inspect(reason_class(reason))}"
        )

        :ok
    end

    :ok
  end

  # Public (def, defp->def): re-landed from the pre-undock source (95d4243d) —
  # the armstrong idiom court calls Peers.build_event/2 directly and the
  # undock demoted it to private.
  @doc false
  @spec build_event(map(), map()) :: map()
  def build_event(record, meta) do
    res_id = Map.get(record, "id")

    %{
      id: "rgw-" <> resource_uri_digest(res_id),
      event_type: "Microsoft.Resources.ResourceWriteSuccess",
      subject: res_id,
      topic: "resources",
      event_time: DateTime.utc_now() |> DateTime.to_iso8601(),
      data: %{
        "resourceUri" => res_id,
        "operationName" => "#{Map.get(record, "type", "Microsoft.Resources")}/write",
        # ARMSTRONG fix 3 (re-landed from 95d4243d): the fallback is minted
        # PER EVENT (make_ref), not deterministic per resource — a digest-based
        # fallback made every event on a resource share one correlationId,
        # destroying correlation.
        "correlationId" => Map.get(meta, :correlation_id, "azb10-" <> inspect(make_ref())),
        "subscription" => Map.get(meta, :subscription)
      }
    }
  end

  defp resource_uri_digest(res_id) do
    res_id
    |> :erlang.phash2()
    |> Integer.to_string()
  end

  defp reason_class(%{__struct__: mod}), do: mod
  defp reason_class(reason) when is_atom(reason), do: reason

  defp reason_class(reason)
       when is_tuple(reason) and tuple_size(reason) > 0 and is_atom(elem(reason, 0)),
       do: elem(reason, 0)

  defp reason_class(_), do: :unknown
end
