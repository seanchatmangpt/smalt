defmodule Smalt.ArmGateway.LRO do
  @moduledoc """
  Long-running-operation (LRO) seam for the ARM gateway.

  Store-backed (`:smalt_operations` via `Smalt.Store`) operation records with a
  configurable completion delay (`Application.get_env(:smalt, :lro_delay_ms, 0)`).
  `start_op/1` persists an InProgress record carrying `startedAtMs` + `delayMs`.
  Since the v26.10.18 one-writer redesign (`rewrite-drafts/
  lib-redesign-wasm-lro.md` Part 2) convergence is OWNED, not emergent:
  `Smalt.ArmGateway.LRO.Sweeper` is the SINGLE terminal writer (the only
  flip-path invoker of the public `evaluate/2` / `fail_closed/2`), the read
  path (`get_op/1`) is a reader that ROUTES its persistence through the
  writer, and the sweeper publishes each terminal through
  `Smalt.ArmGateway.LRO.Notifier` so `await/3` waiters wake on the explicit
  signal. A due InProgress record renders terminal on the first poll (wire
  contract unchanged: 202 + Retry-After until the delay elapses, then 200);
  an InProgress record missing its scheduling fields (only reachable via
  direct writes to the public ETS table — see `evaluate/1`) fails closed at
  read time, never wedged; the same holds for any record whose "status"
  member is missing or not a binary (lens-10: fail-closed at read).
  There is no process-lifetime coupling: completion is a pure function of the
  stored record and the clock, so an operation started from a short-lived
  Bandit request process still flips on a later poll. The terminal flip is
  ALSO driven at rest by the sweeper's periodic pass, so an operation never
  polled still reaches terminal in the store.

  The router exposes GET `/subscriptions/:sub/operations/:op_id`, and 202
  responses carry `Azure-AsyncOperation`, `Location` and `Retry-After` headers.
  """

  alias Smalt.Store

  @lro_await_msg :lro_terminal

  @doc """
  Starts an operation for `resource_id` (a full ARM id). Returns the operation
  record with status "InProgress".
  """
  def start_op(resource_id) do
    op_id = :crypto.strong_rand_bytes(12) |> Base.encode16(case: :lower)
    sub = subscription_of(resource_id)
    delay = Application.get_env(:smalt, :lro_delay_ms, 0)

    # Fail closed on config: a non-integer :lro_delay_ms would mint records
    # that route to the incomplete-record Failed terminal at first poll —
    # every operation in the deployment silently fails (lens-9 cycle-7).
    if not is_integer(delay) do
      raise ArgumentError,
            ":smalt :lro_delay_ms must be an integer (milliseconds), got: #{inspect(delay)}"
    end

    record = %{
      "id" => "/subscriptions/#{sub}/operations/#{op_id}",
      "name" => op_id,
      "status" => "InProgress",
      "startTime" => now_iso(),
      "endTime" => nil,
      "resourceId" => resource_id,
      "startedAtMs" => System.system_time(:millisecond),
      "delayMs" => delay
    }

    :ok = Store.put(:smalt_operations, op_id, record)
    record
  end

  @doc """
  Returns `{:ok, record}` | `:error` for an operation id.

  Since the v26.10.18 one-writer redesign (`rewrite-drafts/
  lib-redesign-wasm-lro.md` Part 2) this is a PURE READER on the wire-record
  path: it never calls `Store.put` itself. A due InProgress record and a
  malformed record each compute their terminal VIEW in memory and route the
  persistence through the SINGLE terminal writer — a synchronous call to
  `Smalt.ArmGateway.LRO.Sweeper` (`{:flip_due, key}` / `{:fail_closed, key,
  record}`), the only process that invokes `evaluate/2` / `fail_closed/2` on
  the flip path. The sweeper's reply (the persisted terminal) is returned;
  if the sweeper is down, the computed VIEW is returned instead (fail-safe,
  disclosed: store convergence then waits for the next sweep pass / writer
  restart, bounded by the sweep interval).
  """
  def get_op(op_id) do
    case Store.get(:smalt_operations, op_id) do
      {:ok, %{"status" => "InProgress"} = record} -> {:ok, evaluate_via_writer(record, op_id)}
      # A binary status that is not InProgress is a terminal vocabulary (the
      # router's default-terminal principle: anything not InProgress renders
      # 200) — pass through untouched, never rewrite an externally-authored
      # terminal.
      {:ok, %{"status" => status} = record} when is_binary(status) -> {:ok, record}
      # Missing or non-binary "status": a malformed record no in-codebase
      # writer can produce (start_op/1 and evaluate/2 always write a binary
      # status). It would otherwise sit at rest forever, never evaluated, and
      # poll 200 with NO status member — the mirror of the lens-8 livelock
      # (lens-10 cycle-2, measured). Fail closed via the single writer
      # (bypassing the scheduling clause, which could otherwise return a
      # status-less record unchanged during its delay window).
      {:ok, record} when is_map(record) -> {:ok, fail_closed_via_writer(record, op_id)}
      # A NON-MAP record (list/integer/... under an operations key — only
      # reachable via a direct external write) previously crashed the poll
      # with BadMapError (wire 500-forever, lens-10 cycle-3, measured — same
      # class as the lens-9 cycle-6 crash face). Fail closed on a fresh
      # minimal terminal via the single writer: the store converges to the
      # typed Failed record, and the terminal's malformed/absent "id" makes
      # it 404 (OperationNotFound) through the subscription-scoped poll —
      # deny-by-default, never a 500.
      {:ok, _non_map_record} -> {:ok, fail_closed_via_writer(%{}, op_id)}
      other -> other
    end
  end

  @doc """
  As `get_op/1`, but additionally verifies the operation record belongs to
  `expected_sub` (the `:sub` segment of the polling URL). A cross-subscription
  poll of another subscription's operation id returns `:error` (404
  OperationNotFound), never the foreign record.
  """
  def get_op(op_id, expected_sub) do
    case get_op(op_id) do
      {:ok, record} ->
        if scoped?(record, expected_sub), do: {:ok, record}, else: :error

      # Deny by default: a record whose id is missing or not a well-formed
      # subscription-scoped id does not PROVE ownership, so it is never
      # returned across a subscription-scoped poll (lens-9 cycle-5 — the old
      # `other -> other` leaked malformed records to foreign subscribers).
      _ ->
        :error
    end
  end

  @doc """
  Pure ownership predicate: does `record`'s `id` prove it belongs to
  `expected_sub` (the `:sub` segment of the polling URL)? A missing or
  malformed id never proves ownership. Shared by `get_op/2` and the
  Notifier's deny-by-default awaiter registration.
  """
  def scoped?(record, expected_sub)

  def scoped?(%{"id" => "/subscriptions/" <> rest}, expected_sub) do
    case String.split(rest, "/") do
      [^expected_sub | _] -> true
      _ -> false
    end
  end

  def scoped?(_, _), do: false

  @doc """
  Pure clock predicate: is this InProgress record's delay fully elapsed?
  Malformed scheduling fields are NOT due (they route to `fail_closed/2`
  through the writer instead). Used by the Notifier's due-check timer.
  """
  def due?(%{"startedAtMs" => started, "delayMs" => delay})
      when is_integer(started) and is_integer(delay) do
    System.system_time(:millisecond) - started >= delay
  end

  def due?(_), do: false

  @doc """
  Waits for `op_id` to reach a terminal status. Store-first: a terminal
  VIEW returns immediately. Otherwise the caller registers as a monitored
  waiter with `Smalt.ArmGateway.LRO.Notifier` and blocks on the explicit
  terminal signal; on notifier-down (or a registration race) it falls back
  to bounded store polling — the signal layer is an optimization, never
  correctness.

  Returns:

    - `{:ok, record}` — the terminal record (Succeeded or Failed vocabulary)
    - `{:error, :timeout}` — typed timeout at `timeout` ms
    - `:error` — unknown op id, or (with `expected_sub`) ownership not
      proven — deny-by-default, matching `get_op/2`

  The `expected_sub` clause (`await/3`) mirrors `get_op/2`: a
  cross-subscription await is refused WITHOUT registering any waiter.
  """
  def await(op_id, timeout \\ 5_000) when is_integer(timeout) and timeout >= 0 do
    do_await(op_id, nil, timeout)
  end

  def await(op_id, expected_sub, timeout) when is_binary(expected_sub) do
    do_await(op_id, expected_sub, timeout)
  end

  defp do_await(op_id, expected_sub, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout

    # Store-first fast path (also routes any due/malformed persistence
    # through the single writer).
    case get_scoped(op_id, expected_sub) do
      {:ok, %{"status" => status} = record} when is_binary(status) and status != "InProgress" ->
        {:ok, record}

      {:ok, _in_progress_view} ->
        await_registered(op_id, expected_sub, deadline)

      # :error (not found / denied) — deny-by-default, no waiter.
      :error ->
        :error
    end
  end

  defp await_registered(op_id, expected_sub, deadline) do
    notifier_pid = Process.whereis(Smalt.ArmGateway.LRO.Notifier)

    mref =
      case notifier_pid do
        nil -> nil
        pid -> Process.monitor(pid)
      end

    case Smalt.ArmGateway.LRO.Notifier.register(op_id, expected_sub) do
      {:ok, _ref, {:terminal, record}} ->
        demonitor_notifier(mref)
        {:ok, record}

      {:ok, ref, nil} ->
        await_loop(op_id, ref, mref, expected_sub, deadline)

      {:error, :notifier_down} ->
        fallback_loop(op_id, expected_sub, deadline)

      {:error, _deny_or_missing} ->
        demonitor_notifier(mref)
        :error
    end
  end

  defp await_loop(op_id, ref, mref, expected_sub, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    cond do
      remaining <= 0 ->
        cleanup_waiter(op_id, ref, mref)
        {:error, :timeout}

      true ->
        receive do
          {@lro_await_msg, ^op_id, record} ->
            demonitor_notifier(mref)
            {:ok, record}

          {:DOWN, ^mref, :process, _pid, _reason} ->
            # Notifier died mid-await: fail-safe, fall back to bounded store
            # polling. A late terminal signal (racing the DOWN) is still
            # accepted by the fallback loop's receive clause.
            fallback_loop(op_id, expected_sub, deadline)
        after
          remaining ->
            cleanup_waiter(op_id, ref, mref)
            {:error, :timeout}
        end
    end
  end

  # Scoped-or-unscoped read used by await: nil sub -> unscoped get_op/1.
  defp get_scoped(op_id, nil), do: get_op(op_id)

  defp get_scoped(op_id, expected_sub), do: get_op(op_id, expected_sub)

  # Bounded store-poll fallback (notifier-down fail-safe). Runtime-owned
  # timing via `receive after` with the remaining budget, capped at 50ms per
  # pass — never `Process.sleep`.
  defp fallback_loop(op_id, expected_sub, deadline) do
    case get_scoped(op_id, expected_sub) do
      {:ok, %{"status" => status} = record} when is_binary(status) and status != "InProgress" ->
        {:ok, record}

      _ ->
        remaining = deadline - System.monotonic_time(:millisecond)

        if remaining <= 0 do
          {:error, :timeout}
        else
          receive do
            {@lro_await_msg, ^op_id, record} -> {:ok, record}
          after
            min(remaining, 50) -> fallback_loop(op_id, expected_sub, deadline)
          end
        end
    end
  end

  defp cleanup_waiter(op_id, ref, mref) do
    demonitor_notifier(mref)
    Smalt.ArmGateway.LRO.Notifier.unregister(op_id, ref)
    :ok
  end

  defp demonitor_notifier(nil), do: :ok
  defp demonitor_notifier(mref), do: Process.demonitor(mref, [:flush])

  # -- single-writer routing (read path never persists) --------------------------

  @writer_call_timeout_ms 5_000

  # Due InProgress record: ask the SINGLE terminal writer to persist the
  # flip; return its persisted terminal. On an unreachable/timeout writer,
  # return the computed view without persisting (disclosed fail-safe).
  defp evaluate_via_writer(record, op_id) do
    sched_valid? = is_integer(record["startedAtMs"]) and is_integer(record["delayMs"])

    cond do
      sched_valid? and due?(record) ->
        case writer_call({:flip_due, op_id}) do
          {:ok, terminal} -> terminal
          _ -> view_only_evaluate(record)
        end

      sched_valid? ->
        # Not yet due: InProgress view, untouched.
        record

      true ->
        # Malformed scheduling fields (missing/non-integer): fail closed via
        # the single writer — never return the InProgress record unchanged
        # (lens-8/9/10 fail-closed vocabulary).
        fail_closed_via_writer(record, op_id)
      end
  end

  defp fail_closed_via_writer(record, op_id) do
    case writer_call({:fail_closed, op_id, record}) do
      {:ok, terminal} -> terminal
      _ -> view_only_fail_closed(op_id)
    end
  end

  defp writer_call(req) do
    try do
      GenServer.call(Smalt.ArmGateway.LRO.Sweeper, req, @writer_call_timeout_ms)
    catch
      :exit, _ -> :writer_down
    end
  end

  # In-memory terminal views — computed with the SAME vocabulary the writer
  # persists, minus the store write.
  defp view_only_evaluate(record) do
    record
    |> Map.delete("startedAtMs")
    |> Map.delete("delayMs")
    |> Map.put("status", "Succeeded")
    |> Map.put("endTime", now_iso())
  end

  defp view_only_fail_closed(op_id) do
    %{
      "name" => op_id,
      "status" => "Failed",
      "endTime" => now_iso(),
      "error" => %{
        "code" => "OperationRecordIncomplete",
        "message" =>
          "The operation record is missing or has malformed control fields " <>
            "(status/startedAtMs/delayMs) and cannot be evaluated; the operation was failed " <>
            "instead of wedging in InProgress."
      }
    }
  end

  @doc """
  Pure function of the record + clock: flips the status to Succeeded when the
  delay has fully elapsed and persists the terminal record. A record missing
  or carrying malformed scheduling fields routes to `fail_closed/2` instead.

  PUBLIC precisely so the single terminal writer
  (`Smalt.ArmGateway.LRO.Sweeper` — every flip-path invocation, whether from
  the periodic pass or a read-path-routed request, happens here) drives the
  SAME function and cannot diverge: a swept record and a routed record
  converge to the identical persisted terminal.
  The terminal is persisted under the STORE KEY the caller used (`op_id`),
  never `record["name"]` — in the mint path the two are identical, but an
  incomplete record can lack "name", and persisting under nil re-livelocks
  the polled key (lens-9 cycle-2, measured).
  """
  def evaluate(
        %{"startedAtMs" => started, "delayMs" => delay} = record,
        op_id
      )
      when is_integer(started) and is_integer(delay) do
    if System.system_time(:millisecond) - started >= delay do
      record =
        record
        |> Map.delete("startedAtMs")
        |> Map.delete("delayMs")
        |> Map.put("status", "Succeeded")
        |> Map.put("endTime", now_iso())

      :ok = Store.put(:smalt_operations, op_id, record)
      record
    else
      record
    end
  end

  # A record missing scheduling fields (livelock face, lens-8 fence (13)) OR
  # carrying malformed ones (non-integer startedAtMs/delayMs — the naive
  # clause raised ArithmeticError on every poll, a wire 500-forever crash
  # face, lens-9 cycle-6) can only come from outside the mint path —
  # Store.put/3 is a single atomic :ets.insert of the whole record and
  # start_op/1 always writes both fields as integers, so no in-codebase
  # writer can produce these shapes (lens-9 cycle-1 root cause). They must
  # still terminate: flip to Failed with a typed error member and persist the
  # terminal record. Real Azure operations never wedge in InProgress and a
  # poll never 500s.
  def evaluate(record, op_id) do
    fail_closed(record, op_id)
  end

  @doc """
  The persisted Failed terminal for ANY malformed record shape, regardless of
  which control field is missing or malformed (missing scheduling fields,
  non-integer scheduling fields, missing/non-binary status, non-map records).
  Always persists under the store key the caller used, always repairs "name",
  always carries the typed error member. `get_op/1`'s malformed-status and
  non-map branches, `evaluate/2`'s fallback clause, AND the sweeper all route
  here, so no external-write shape wedges (lens-10 cycle-2 — a status-less
  record previously sat at rest forever and polled 200 with NO status member,
  the mirror of the lens-8 livelock).
  """
  def fail_closed(record, op_id) do
    record =
      record
      |> Map.put("name", op_id)
      |> Map.put("status", "Failed")
      |> Map.put("endTime", now_iso())
      |> Map.put("error", %{
        "code" => "OperationRecordIncomplete",
        "message" =>
          "The operation record is missing or has malformed control fields " <>
            "(status/startedAtMs/delayMs) and cannot be evaluated; the operation was failed " <>
            "instead of wedging in InProgress."
      })

    :ok = Store.put(:smalt_operations, op_id, record)
    record
  end

  defp subscription_of("/subscriptions/" <> rest) do
    [sub | _] = String.split(rest, "/")
    sub
  end

  defp subscription_of(_), do: "00000000-0000-0000-0000-000000000000"

  defp now_iso do
    DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
  end
end

defmodule Smalt.ArmGateway.LRO.Notifier do
  @moduledoc """
  Explicit completion-signal hub for ARM LRO operations (v26.10.18 lib
  redesign, Part 2 of
  `docs/jira/v26.10.18/rewrite-drafts/lib-redesign-wasm-lro.md`).

  SIGNAL layer only — never writes the store. Every persistence of a
  terminal transition flows through the single terminal writer, the
  `Smalt.ArmGateway.LRO.Sweeper` process (the only flip-path component that
  invokes the public `LRO.evaluate/2` / `LRO.fail_closed/2` persistence
  functions), and the sweeper publishes the terminal through this GenServer
  via an explicit cast so monitored waiters (`LRO.await/3`) wake on the
  signal instead of polling.

  - Waiter registry `op_id -> ref -> {pid, monitor_ref}`, monitored, dead
    waiters reaped on `:DOWN`.
  - On registration while InProgress, a one-shot `:due_check` timer fires at
    the record's remaining delay: due InProgress -> cast the single writer
    `{:flip_due, op_id}`; already-terminal store record -> published
    read-only; malformed -> writer fail-closed repair cast.
  - Deny-by-default registration: with `expected_sub`, the record's `id`
    must prove ownership (`LRO.scoped?/2`) or the registration is refused
    (`:error, :denied`); missing/malformed records refuse `:not_found`.
  - Fail-safe, never correctness: `LRO.await/3` monitors this process and
    falls back to bounded store polling on `:DOWN`; the sweeper still flips
    at rest regardless of this process.
  """

  use GenServer
  require Logger

  alias Smalt.ArmGateway.LRO
  alias Smalt.ArmGateway.LRO.Sweeper
  alias Smalt.Store

  @await_msg :lro_terminal
  # P2-03: bound Notifier->Sweeper cast dispatches so runaway flip/repair
  # traffic cannot grow the Sweeper mailbox without limit.
  @max_cast_queue_len 4_096

  @doc "Terminal message tag delivered to waiters: `{:lro_terminal, op_id, record}`."
  def await_msg, do: @await_msg

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    Process.set_label(%{service: :arm, role: :lro_notifier})
    {:ok, %{waiters: %{}}}
  end

  @doc """
  Registers a waiter for `op_id`. Replies:

    - `{:ok, nil, {:terminal, record}}` — already terminal; no waiter entry
      is created (the caller completes from this record directly)
    - `{:ok, ref, nil}` — waiter registered (monitored); due-check timer
      scheduled while the record is InProgress
    - `{:error, :not_found}` — no record (or a malformed record) under
      `op_id`
    - `{:error, :denied}` — `expected_sub` given and ownership not proven
    - `{:error, :notifier_down}` — Notifier unreachable (await falls back
      to bounded store polling)
  """
  def register(op_id, expected_sub) when is_binary(op_id) do
    try do
      GenServer.call(__MODULE__, {:register, op_id, expected_sub})
    catch
      :exit, _ -> {:error, :notifier_down}
    end
  end

  @doc "Removes a waiter created by `register/2` (the await-timeout path)."
  def unregister(op_id, ref) do
    try do
      GenServer.call(__MODULE__, {:unregister, op_id, ref})
    catch
      :exit, {:noproc, _} ->
        :ok

      :exit, {:shutdown, _} ->
        :ok

      :exit, :shutdown ->
        :ok

      :exit, :normal ->
        :ok

      :exit, reason ->
        Logger.warning(
          "Smalt.ArmGateway.LRO.Notifier: unexpected exit during unregister: #{inspect(Smalt.SafeLog.reason_class(reason))}"
        )

        :ok
    end
  end

  @impl true
  def handle_call({:register, op_id, expected_sub}, from, state) do
    case Store.get(:smalt_operations, op_id) do
      {:ok, %{"status" => status} = record} when is_binary(status) and status != "InProgress" ->
        if expected_sub && not LRO.scoped?(record, expected_sub) do
          # Deny-by-default applies to terminal records too: a foreign
          # subscriber never receives the record, terminal or not.
          {:reply, {:error, :denied}, state}
        else
          # Already terminal: no waiter entry is created — the caller
          # completes from this record directly.
          {:reply, {:ok, nil, {:terminal, record}}, state}
        end

      {:ok, record}
      when not is_map_key(record, "status") or
             not is_binary(:erlang.map_get("status", record)) ->
        # Malformed (status-less / non-binary status): route the fail-closed
        # repair through the single writer (which publishes on completion)
        # and refuse registration — the await caller's store-first get_op
        # already returned the fail-closed view.
        # (W2 compile-freeze unblock: guard-legal :erlang.map_get/2 replaces
        # Access.get/2 in guard; semantics identical — disclosed per SLA.)
        bounded_cast(Sweeper, {:fail_closed, op_id, record})
        {:reply, {:error, :not_found}, state}

      {:ok, record} ->
        if expected_sub && not LRO.scoped?(record, expected_sub) do
          # Deny-by-default: no proof of ownership, no waiter registration.
          {:reply, {:error, :denied}, state}
        else
          ref = make_ref()
          {pid, _tag} = from
          mref = Process.monitor(pid)
          state = put_waiter(state, op_id, ref, pid, mref)

          schedule_due_check(record, op_id)
          {:reply, {:ok, ref, nil}, state}
        end

      :error ->
        {:reply, {:error, :not_found}, state}
    end
  end

  def handle_call({:unregister, op_id, ref}, _from, state) do
    state =
      case get_in(state.waiters, [op_id, ref]) do
        {_pid, mref} ->
          true = Process.demonitor(mref, [:flush])
          remove_waiter(state, op_id, ref)

        nil ->
          state
      end

    {:reply, :ok, state}
  end

  # Sweeper -> Notifier explicit publish after the single-writer persist.
  @impl true
  def handle_cast({:terminal, op_id, record}, state) do
    {:noreply, wake(op_id, {@await_msg, op_id, record}, state)}
  end

  @impl true
  def handle_info({:due_check, op_id}, state) do
    # IMPL-25 (Armstrong tenet 5, selective drain): every waiter registration
    # schedules its own one-shot `{:due_check, op_id}` timer, so a burst of
    # registrations on ONE op queues N duplicate checks. Each check is an
    # idempotent store re-read whose result is monotone (InProgress -> terminal
    # only), and the check we are already running executes at a time >= any
    # drained duplicate would have — so latest-wins coalescing of same-op
    # duplicates preserves semantics exactly. Different ops' checks are never
    # touched (selective: only `^op_id` matches are drained).
    state = drain_due_checks(op_id, state)

    case Store.get(:smalt_operations, op_id) do
      {:ok, %{"status" => "InProgress"} = record} ->
        if LRO.due?(record) do
          # Signal the SINGLE writer; the Notifier never persists.
          bounded_cast(Sweeper, {:flip_due, op_id})
        end

        {:noreply, state}

      {:ok, %{"status" => status} = record} when is_binary(status) ->
        # Store already terminal (a writer flip the waiter's signal missed):
        # publish the store record. Read-only.
        {:noreply, wake(op_id, {@await_msg, op_id, record}, state)}

      {:ok, malformed_record} ->
        bounded_cast(Sweeper, {:fail_closed, op_id, malformed_record})
        {:noreply, state}

      :error ->
        # Evicted or never existed: no signal. An await on a vanished op
        # times out typed from the store-first/fallback path.
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, mref, :process, _pid, _reason}, state) do
    {:noreply, drop_by_monitor(state, mref)}
  end

  defp bounded_cast(server, msg) do
    case GenServer.whereis(server) do
      pid when is_pid(pid) ->
        case Process.info(pid, :message_queue_len) do
          {:message_queue_len, len} when len >= @max_cast_queue_len ->
            tag = if is_tuple(msg) and tuple_size(msg) > 0, do: elem(msg, 0), else: :unknown

            Logger.warning(
              "[LRO.Notifier] shedding #{tag} cast to #{inspect(server)} " <>
                "(message_queue_len=#{len}, max=#{@max_cast_queue_len}; periodic sweep will converge)"
            )

            :shed

          _ ->
            GenServer.cast(server, msg)
        end

      nil ->
        GenServer.cast(server, msg)
    end
  end

  # -- internals ----------------------------------------------------------------

  # Drains every queued `{:due_check, ^op_id}` duplicate (receive + after 0,
  # bounded by the mailbox contents — never a sleep; receive-after-0 is a
  # mailbox observation, not time-based coordination). Unrelated messages
  # (other ops' checks, :DOWN, casts, calls) pass through untouched.
  defp drain_due_checks(op_id, state) do
    receive do
      {:due_check, ^op_id} -> drain_due_checks(op_id, state)
    after
      0 -> state
    end
  end

  # Schedules the one-shot due check at the record's remaining delay (>= 0).
  defp schedule_due_check(
         %{"startedAtMs" => started, "delayMs" => delay, "status" => status},
         op_id
       )
       when is_integer(started) and is_integer(delay) and status == "InProgress" do
    remaining = max(0, started + delay - System.system_time(:millisecond))
    Process.send_after(self(), {:due_check, op_id}, remaining + 1)
  end

  defp schedule_due_check(_record, _op_id), do: :ok

  defp put_waiter(state, op_id, ref, pid, mref) do
    waiters =
      Map.update(state.waiters, op_id, %{ref => {pid, mref}}, fn refs ->
        Map.put(refs, ref, {pid, mref})
      end)

    %{state | waiters: waiters}
  end

  defp remove_waiter(state, op_id, ref) do
    case Map.fetch(state.waiters, op_id) do
      {:ok, refs} ->
        case Map.delete(refs, ref) do
          empty when empty == %{} -> %{state | waiters: Map.delete(state.waiters, op_id)}
          rest -> %{state | waiters: Map.put(state.waiters, op_id, rest)}
        end

      :error ->
        state
    end
  end

  # Wakes every waiter registered under op_id, demonitors each, and drops
  # the op's registry entry. Multiple waiters per op are all woken.
  defp wake(op_id, msg, state) do
    case Map.fetch(state.waiters, op_id) do
      {:ok, refs} ->
        Enum.each(refs, fn {_ref, {pid, mref}} ->
          true = Process.demonitor(mref, [:flush])
          send(pid, msg)
        end)

        %{state | waiters: Map.delete(state.waiters, op_id)}

      :error ->
        state
    end
  end

  defp drop_by_monitor(state, mref) do
    Enum.reduce(state.waiters, state, fn {op_id, refs}, acc ->
      case Enum.find(refs, fn {_ref, {_pid, m}} -> m == mref end) do
        {ref, _waiter} -> remove_waiter(acc, op_id, ref)
        nil -> acc
      end
    end)
  end
end

defmodule Smalt.ArmGateway.LRO.Sweeper do
  @moduledoc """
  Periodic at-rest terminality driver + opt-in retention eviction for ARM LRO
  operation records (`:smalt_operations`), closing
  `GAP(lro-lazy-terminality)` (at-rest face) and `GAP(lro-retention-unbounded)`
  (v26.10.14, V261014-05).

  - **Trigger**: periodic `Process.send_after` loop, interval
    `Application.get_env(:smalt, :lro_sweep_interval_ms, 30_000)`. Started as a
    child of `Smalt.Supervisor` (same pattern as `Smalt.AmqpBroker` — the
    gateway has no supervisor of its own), never under a request process.
  - **Flip pass**: every InProgress record whose delay has fully elapsed —
    and every malformed record — is driven through `Smalt.ArmGateway.LRO`'s
    PUBLIC `evaluate/2` / `fail_closed/2`. Since the v26.10.18 one-writer
    redesign (lib-redesign-wasm-lro.md Part 2) this process is the SINGLE
    terminal writer: the read path (`LRO.get_op/1`) and the Notifier's
    due-check route their persistence here (`flip_key/2`, `{:fail_closed, _}`
    requests), so swept and routed records converge to the identical
    persisted terminal and the two paths cannot diverge. Each flip is
    published through `Smalt.ArmGateway.LRO.Notifier` so `LRO.await/3`
    waiters wake on the explicit signal.
  - **Eviction pass** (when `Application.get_env(:smalt, :lro_retention_ms,
    3_600_000)` is a non-negative integer): terminal records (`status` ≠
    `"InProgress"`) whose parsed `endTime` is older than the window are
    deleted, oldest-terminal-first. **InProgress records are never evicted at
    any age.** Default `3_600_000` ms (1 hour) bounds terminal accumulation;
    configuring `:infinity` explicitly disables eviction.

  Fail-closed contract (matches `Smalt.Amqp.Sweeper`): a scan failure raises
  and crashes this GenServer; the supervisor restart is the honest signal.

  Idempotence/concurrency: `Store.put/3` is a single atomic insert of the
  whole record; a sweep racing a wire poll writes byte-identical terminal
  bodies (second-truncated `endTime`), so the store converges to ONE terminal
  without a lock (fenced in `test/lro_test.exs`).
  """

  use GenServer
  require Logger

  alias Smalt.ArmGateway.LRO
  alias Smalt.ArmGateway.LRO.Notifier
  alias Smalt.Store

  @tick_key {__MODULE__, :tick_ms}
  @default_tick_ms 30_000
  # P2-03: bound Sweeper->Notifier cast dispatches so runaway flip passes
  # cannot grow the Notifier mailbox without limit.
  @max_cast_queue_len 4_096
  @default_retention_ms 3_600_000

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  # -- single-writer request API -------------------------------------------------
  # The v26.10.18 one-writer redesign (lib-redesign-wasm-lro.md Part 2) makes
  # THIS process the single terminal writer on the flip path: the read path
  # (`LRO.get_op/1`) and the Notifier's due-check route due/malformed
  # persistence here via these requests instead of writing themselves. Every
  # flip below persists through the PUBLIC shared `LRO.evaluate/2` /
  # `LRO.fail_closed/2` (sole terminal-transition authority) and publishes the
  # terminal through the Notifier via an explicit cast.

  @doc """
  Single-writer flip of ONE key: an InProgress record past its delay is
  evaluated (and persisted terminal) through the shared `LRO.evaluate/2`;
  anything else is returned unchanged (`{:ok, record}` / `{:error,
  :not_found}`), always idempotent. Used by the read path (`LRO.get_op/1`)
  and the Notifier's due-check cast.
  """
  def flip_key(server \\ __MODULE__, key) do
    GenServer.call(server, {:flip_due, key}, 10_000)
  end

  @impl true
  def handle_call({:flip_due, key}, _from, state) do
    {:reply, flip_key_write(key), state}
  end

  @impl true
  def handle_call({:fail_closed, key, record}, _from, state) do
    {:reply, fail_key_write(key, record), state}
  end

  @impl true
  def handle_call(:sweep, _from, :manual) do
    run_pass()
    {:reply, :ok, :manual}
  end

  @impl true
  def handle_call(:sweep, _from, state) do
    run_pass()
    {:reply, :ok, state}
  end

  # Persist the terminal via the shared evaluate/2, then publish through the
  # Notifier (explicit cast — the sweeper is the ONLY flip-path component
  # invoking evaluate/fail_closed). Idempotent under races: an already-flipped
  # or vanished key replies without publishing.
  defp flip_key_write(key) do
    case Store.get(:smalt_operations, key) do
      {:ok, %{"status" => "InProgress"} = record} ->
        case LRO.evaluate(record, key) do
          %{"status" => "InProgress"} = unchanged ->
            # Not yet due (race with a concurrent flip): untouched.
            {:ok, unchanged}

          terminal ->
            bounded_cast(Notifier, {:terminal, key, terminal})
            {:ok, terminal}
        end

      {:ok, record} ->
        {:ok, record}

      :error ->
        {:error, :not_found}
    end
  end

  defp fail_key_write(key, record) do
    terminal = LRO.fail_closed(record, key)
    bounded_cast(Notifier, {:terminal, key, terminal})
    {:ok, terminal}
  end

  # -- GenServer ----------------------------------------------------------------

  @doc """
  Run one full pass immediately (flip pass, then eviction pass when
  `:lro_retention_ms` is enabled). Also invoked by the periodic tick.
  Returns `:ok`.
  """
  def sweep_now(server \\ __MODULE__) do
    GenServer.call(server, :sweep)
  end

  @doc """
  One flip pass over `:smalt_operations`: every InProgress record past
  `startedAtMs + delayMs` is persisted terminal via the SHARED `evaluate/2`;
  every malformed InProgress record (missing/non-integer scheduling fields)
  is persisted Failed via the SHARED `fail_closed/2`. Already-terminal and
  not-yet-due records are untouched (zero writes).
  """
  def flip_pass do
    now = System.system_time(:millisecond)

    :smalt_operations
    |> Store.keys()
    |> Enum.each(fn key ->
      case Store.get(:smalt_operations, key) do
        {:ok, %{"status" => "InProgress"} = record} ->
          evaluate_if_due(record, key, now)

        {:ok, %{"status" => status}} when is_binary(status) ->
          :ok

        {:ok, record} when is_map(record) ->
          terminal = LRO.fail_closed(record, key)
          bounded_cast(Notifier, {:terminal, key, terminal})

        {:ok, _non_map_record} ->
          terminal = LRO.fail_closed(%{}, key)
          bounded_cast(Notifier, {:terminal, key, terminal})

        _ ->
          :ok
      end
    end)

    :ok
  end

  # The record is due (or malformed) -> drive the shared function and publish
  # the terminal through the Notifier; still InProgress -> untouched. Malformed
  # scheduling fields route to the fail_closed clause of evaluate/2 (public),
  # identical to the read path's routed request.
  defp evaluate_if_due(%{"startedAtMs" => started, "delayMs" => delay} = record, key, now)
       when is_integer(started) and is_integer(delay) do
    if now - started >= delay do
      case LRO.evaluate(record, key) do
        %{"status" => "InProgress"} -> :ok
        terminal -> bounded_cast(Notifier, {:terminal, key, terminal})
      end
    else
      :ok
    end
  end

  defp evaluate_if_due(record, key, _now) do
    terminal = LRO.evaluate(record, key)
    bounded_cast(Notifier, {:terminal, key, terminal})
    :ok
  end

  defp bounded_cast(server, msg) do
    case GenServer.whereis(server) do
      pid when is_pid(pid) ->
        case Process.info(pid, :message_queue_len) do
          {:message_queue_len, len} when len >= @max_cast_queue_len ->
            tag = if is_tuple(msg) and tuple_size(msg) > 0, do: elem(msg, 0), else: :unknown

            Logger.warning(
              "[LRO.Sweeper] shedding #{tag} cast to #{inspect(server)} " <>
                "(message_queue_len=#{len}, max=#{@max_cast_queue_len}; store already terminal)"
            )

            :shed

          _ ->
            GenServer.cast(server, msg)
        end

      nil ->
        GenServer.cast(server, msg)
    end
  end

  @doc """
  Retention eviction pass. Eligibility: terminal (`status` ≠ `"InProgress"`)
  AND parsed `endTime` older than the `:lro_retention_ms` window (default
  `3_600_000` ms / 1 hour); evicted oldest-terminal-first (`endTime` ascending).
  InProgress NEVER evicted. `:infinity` or any non-integer config evicts nothing
  (fail-closed like `:lro_delay_ms`).
  """
  def eviction_pass do
    case Application.get_env(:smalt, :lro_retention_ms, @default_retention_ms) do
      :infinity -> :ok
      ms when is_integer(ms) and ms >= 0 -> eviction_pass(ms)
      _ -> :ok
    end
  end

  @doc """
  Explicit-retention eviction pass: identical eligibility rules to
  `eviction_pass/0` but the window is passed directly rather than read from
  `:lro_retention_ms` — no global application-env mutation. `eviction_pass(0)`
  evicts every terminal record (endTime <= now), so the enclave lifecycle can
  reclaim its own operation rows. InProgress records are NEVER evicted at any
  retention, including 0.
  """
  def eviction_pass(retention_ms) when is_integer(retention_ms) and retention_ms >= 0 do
    cutoff = System.system_time(:millisecond) - retention_ms

    :smalt_operations
    |> Store.keys()
    |> Enum.flat_map(fn key ->
      case Store.get(:smalt_operations, key) do
        {:ok, %{"status" => status, "endTime" => end_iso} = _record}
        when status != "InProgress" and is_binary(end_iso) ->
          case DateTime.from_iso8601(end_iso) do
            {:ok, dt, _off} -> [{key, DateTime.to_unix(dt, :millisecond)}]
            _ -> []
          end

        _ ->
          []
      end
    end)
    |> Enum.sort_by(fn {_key, end_ms} -> end_ms end)
    |> Enum.each(fn {key, end_ms} ->
      # retention 0 means "reclaim everything already terminal": the
      # second-truncated endTime can legitimately equal the cutoff to the
      # millisecond, so the boundary is inclusive there (never a residual
      # terminal row from the same clock second).
      if (retention_ms == 0 and end_ms <= cutoff) or end_ms < cutoff,
        do: Store.delete(:smalt_operations, key)
    end)

    :ok
  end

  # -- GenServer ----------------------------------------------------------------

  @impl true
  def init(opts) do
    Process.set_label(%{service: :arm, role: :lro_sweeper})
    tick_ms =
      opts[:tick_ms] || Application.get_env(:smalt, :lro_sweep_interval_ms, @default_tick_ms)

    # tick_ms: :manual (or any non-positive-integer) disables the periodic
    # tick entirely: init fires NO pass and the instance is driven only by
    # explicit sweep_now/1. Test-owned instances use this so no background
    # pass can land between before/after reads; the app-owned default is
    # byte-identical to the previous behavior.
    if is_integer(tick_ms) and tick_ms > 0 do
      :persistent_term.put(@tick_key, tick_ms)
      Process.send_after(self(), :tick, 0)
      {:ok, %{tick_ms: tick_ms}}
    else
      {:ok, :manual}
    end
  end

  # Notifier due-check (and any async single-writer trigger) flips here.
  @impl true
  def handle_cast({:flip_due, key}, state) do
    flip_key_write(key)
    {:noreply, state}
  end

  @impl true
  def handle_cast({:fail_closed, key, record}, state) do
    fail_key_write(key, record)
    {:noreply, state}
  end

  @impl true
  def handle_info(:tick, :manual), do: {:noreply, :manual}

  @impl true
  def handle_info(:tick, state) do
    run_pass()
    Process.send_after(self(), :tick, state.tick_ms)
    {:noreply, state}
  end

  defp run_pass do
    if :ets.info(:smalt_operations) == :undefined do
      # AZB-20 interop unblock (disclosed in the AZB-20 receipt): on a
      # control-only plane boot (SMALT_PLANES=control) the data-plane Store —
      # owner of the :smalt_operations ETS table — is not running. The pass
      # no-ops until the table exists instead of crash-looping the whole
      # control plane (topology defect, not a data defect).
      :ok
    else
      flip_pass()
      eviction_pass()
      :ok
    end
  end
end


defmodule Smalt.ArmGateway.Engine.Lro do
  @moduledoc """
  LRO wire-shaping engine (T06, v26.10.29): async response minting and
  terminal poll-body enrichment, extracted verbatim from the router.
  """

  import Plug.Conn
  require Logger
  import Smalt.ArmGateway.Plug.Common
  alias Smalt.Store



  # LRO PUT async response: polling URLs resolve from the client's seat — the
  # same request-authority derivation the OIDC envelopes use (never a hardcoded
  # management.smalt.local).
  def async_put_response(conn, status, op) do
    authority = request_authority(conn)

    conn
    |> put_resp_header("azure-asyncoperation", "#{authority}#{op["id"]}")
    |> put_resp_header("location", "#{authority}#{op["id"]}")
    |> put_resp_header("retry-after", "1")
    |> send_json(status, Jason.encode!(op))
  end

  # WO-19 (v26.10.31 lane 14): the envelope vocabulary moved to
  # Smalt.ArmGateway.Engine.LroEnvelope (canonical: posh
  # internal/dialect/azure/lro.go — byte-parity court
  # lro_parity_test.go). This module keeps only the vendor-neutral state
  # machine (record + clock + fail-closed + Sweeper/Notifier).
end

defmodule Smalt.ArmGateway.Engine.LroEnvelope do
  @moduledoc """
  LRO envelope vocabulary (WO-19, v26.10.31 lane 14) — the Azure/ARM wire
  knowledge split out of `Smalt.ArmGateway.Engine.Lro` so the engine keeps
  only the vendor-neutral state machine (record + clock + fail-closed +
  Sweeper/Notifier, lib/smalt/arm_gateway/lro.ex).

  CANONICAL IMPLEMENTATION: posh/internal/dialect/azure/lro.go
  (LroType/LroAsyncUpdateType/LroWireBody/AsyncEnvelope). The Go dialect
  function is the collapsed form of the 4 duplicated BEAM minters; the two
  stacks agree by byte-parity court
  (posh/internal/dialect/azure/lro_parity_test.go against live BEAM-captured
  bytes, tmp/lane14_capture.exs).

  Per-face 202 law (do NOT unify — wave-1 L3 MED row): deletes mint
  location + retry-after ONLY; creates mint the full azure-asyncoperation
  trio.
  """

  alias Smalt.Store

  # LRO-async types (azurerm polls these via Azure-AsyncOperation)
  # KD-COVERS: KD-111 — widening to the full Azure async set. PUT create ->
  # 202 async for every type below; PUT update stays SYNC 200 for the
  # widened types (AZB-25b law: only create is async at ARM), while the
  # original witness set keeps its 200-async update (lro_async_update_type?/1).
  # DELETE for these types is already sync 200 (handle_child_delete /
  # dedicated delete routes) — no change needed.
  # The LRO Sweeper (Smalt.ArmGateway.LRO.Sweeper.flip_pass/0) is
  # TYPE-BLIND: it drives every InProgress record in :smalt_operations by
  # startedAtMs + delayMs, so new types need no sweeper change.
  def lro_type?(type) do
    type in [
      "Microsoft.Storage/storageAccounts",
      "Microsoft.Compute/virtualMachines",
      "Microsoft.ServiceBus/namespaces",
      "Microsoft.EventHub/namespaces",
      "Microsoft.KeyVault/vaults",
      "Microsoft.DocumentDB/databaseAccounts"
    ]
  end

  # The subset whose PUT UPDATE is also async (original azurerm witness set
  # only — the KD-111 widening deliberately keeps update sync per ARM).
  def lro_async_update_type?(type) do
    type in ["Microsoft.Storage/storageAccounts", "Microsoft.Compute/virtualMachines"]
  end

  # KD-T5-F3: real ARM async-operation terminal bodies carry only operation
  # fields, but azurerm 4.54's storage LRO poller synthesizes the Terraform
  # resource identity from the FINAL poll body — with the bare operation
  # record it produced "Missing Resource Identity After Create" (T5
  # cleanroom wire evidence, tf-apply.log). The terminal wire body is
  # enriched with the target resource's id/name/type plus its stored
  # properties/location; the STORED operation record is untouched (the
  # subscription-scope ownership check still runs on the operation id), so
  # this is a render-time transform only.
  # KD-COVERS: KD-81
  def lro_wire_body(%{"status" => "InProgress"} = op), do: op

  def lro_wire_body(%{"resourceId" => res_id} = op) when is_binary(res_id) do
    enrichment =
      case String.split(res_id, "/") do
        ["", "subscriptions", _sub, "resourceGroups", _rg, "providers", ns, leaf, name] ->
          %{"id" => res_id, "name" => name, "type" => "#{ns}/#{leaf}"}

        _ ->
          %{}
      end

    stored =
      case Store.get(:smalt_resources, String.downcase(res_id)) do
        {:ok, %{"properties" => props, "location" => loc}}
        when is_map(props) and is_binary(loc) ->
          %{"properties" => props, "location" => loc}

        _ ->
          %{}
      end

    # merge order: op base → stored record (resource-like properties/
    # location/tags) → identity enrichment (resource id/name/type wins).
    op
    |> Map.merge(stored)
    |> Map.merge(enrichment)
  end

  def lro_wire_body(op), do: op
end
