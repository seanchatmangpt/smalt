defmodule ExposureLens.MeteringTap do
  @moduledoc """
  Atomic `:ets` loopback request metering tap with read-only `:telemetry.attach/4`
  hooks into existing `~/smalt` events (zero edits to `lib/smalt/`).

  Every admitted call MUST carry an explicit origin class (`:DIRECT`, `:PROXIED`,
  or `:BATCH`); missing or unknown origin class fails closed with `0xEA0E`.
  """

  require Logger

  @table :exposure_lens_metering_tap
  @max_entries 100_000
  @valid_origins [:DIRECT, :PROXIED, :BATCH]
  @default_events [
    [:smalt, :arm, :resource, :write],
    [:smalt, :egress, :peer, :dispatch],
    [:smalt, :aoq, :admission, :decision]
  ]

  @spec start_table(atom()) :: atom()
  def start_table(table \\ @table) do
    case :ets.whereis(table) do
      :undefined ->
        heir =
          case Process.whereis(:init) do
            init when is_pid(init) -> [{:heir, init, []}]
            _ -> []
          end

        try do
          :ets.new(table, [:named_table, :public, :set, {:write_concurrency, true}] ++ heir)
        rescue
          e in ArgumentError ->
            if :ets.whereis(table) != :undefined do
              table
            else
              reraise e, __STACKTRACE__
            end
        end

      _tid ->
        table
    end
  end

  @doc """
  Record one loopback call into exact integer counters (`0xEA0E` if origin missing).

  `@max_entries` is a soft cap under concurrent writers; simultaneous inserts
  may briefly overshoot the cap before subsequent new entries are rejected.
  """
  @spec record_call(atom() | String.t(), term(), non_neg_integer(), atom()) ::
          {:ok, integer()} | {:error, {non_neg_integer(), atom()}}
  def record_call(commitment_id, origin_class, count \\ 1, table \\ @table)

  def record_call(commitment_id, origin_class, count, table)
      when origin_class in @valid_origins and is_integer(count) and count >= 0 and is_atom(table) do
    start_table(table)

    if :ets.member(table, commitment_id) or table_below_cap?(table) do
      pos = origin_position(origin_class)
      new_total = :ets.update_counter(table, commitment_id, {pos, count}, {commitment_id, 0, 0, 0})
      {:ok, new_total}
    else
      {:error, {0xE896, :metering_table_full}}
    end
  end

  def record_call(_commitment_id, origin_class, _invalid_count, table)
      when origin_class in @valid_origins and is_atom(table) do
    {:error, {0xE896, :invalid_call_count}}
  end

  def record_call(_commitment_id, origin_class, _count, table)
      when origin_class in @valid_origins and not is_atom(table) do
    {:error, {0xE896, :invalid_table}}
  end

  def record_call(_commitment_id, _missing_or_invalid, _count, _table) do
    {:error, {0xEA0E, :missing_origin_class}}
  end

  @doc """
  Return the current entry count for `table`.

  Note: `@max_entries` is a soft cap under concurrent writers; concurrent inserts
  may briefly overshoot the cap.
  """
  @spec entry_count(atom()) :: {:ok, non_neg_integer()} | {:error, :table_missing}
  def entry_count(table \\ @table) when is_atom(table) do
    case :ets.whereis(table) do
      :undefined ->
        {:error, :table_missing}

      _tid ->
        case :ets.info(table, :size) do
          size when is_integer(size) -> {:ok, size}
          :undefined -> {:error, :table_missing}
        end
    end
  end

  @doc "Read exact integer counts broken down by origin class and total."
  @spec snapshot(atom() | String.t(), atom()) :: %{
          direct: non_neg_integer(),
          proxied: non_neg_integer(),
          batch: non_neg_integer(),
          total: non_neg_integer()
        }
  def snapshot(commitment_id, table \\ @table) do
    start_table(table)

    case :ets.lookup(table, commitment_id) do
      [{^commitment_id, direct, proxied, batch}] ->
        %{
          direct: direct,
          proxied: proxied,
          batch: batch,
          total: direct + proxied + batch
        }

      [] ->
        %{direct: 0, proxied: 0, batch: 0, total: 0}
    end
  end

  @doc "Attach read-only `:telemetry` handlers to existing `smalt` events."
  @spec attach_smalt_telemetry(atom(), String.t()) :: :ok | {:error, :already_exists}
  def attach_smalt_telemetry(commitment_id, handler_id \\ "exposure-lens-smalt-tap") do
    if Code.ensure_loaded?(:telemetry) and function_exported?(:telemetry, :attach_many, 4) do
      apply(:telemetry, :attach_many, [
        handler_id,
        @default_events,
        &__MODULE__.handle_telemetry_event/4,
        %{commitment_id: commitment_id, table: @table}
      ])
    else
      :ok
    end
  end

  @spec detach_smalt_telemetry(String.t()) :: :ok | {:error, :not_found}
  def detach_smalt_telemetry(handler_id \\ "exposure-lens-smalt-tap") do
    if Code.ensure_loaded?(:telemetry) and function_exported?(:telemetry, :detach, 1) do
      apply(:telemetry, :detach, [handler_id])
    else
      :ok
    end
  end

  @doc false
  def handle_telemetry_event(_event, measurements, metadata, %{
        commitment_id: cid,
        table: table
      })
      when is_map(measurements) and is_map(metadata) do
    origin = Map.get(metadata, :origin_class, :DIRECT)
    count = Map.get(measurements, :count, 1)

    if origin in @valid_origins and is_integer(count) and count > 0 and is_atom(table) do
      case record_call(cid, origin, count, table) do
        {:ok, _} ->
          :ok

        {:error, reason} ->
          Logger.warning("ExposureLens.MeteringTap dropped telemetry event: #{inspect(reason)}")
      end
    end

    :ok
  end

  def handle_telemetry_event(_event, _measurements, _metadata, _config), do: :ok

  defp table_below_cap?(table) do
    case :ets.info(table, :size) do
      size when is_integer(size) -> size < @max_entries
      _ -> false
    end
  end

  defp origin_position(:DIRECT), do: 2
  defp origin_position(:PROXIED), do: 3
  defp origin_position(:BATCH), do: 4
end
