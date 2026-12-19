defmodule Smalt.Aoq.Tables do
  @moduledoc """
  AOQ `:persistent_term` tables (spec §5,
  `docs/jira/v26.11.5/aq-architecture-spec.md`).

  Three single-key tables, boot-write / hot-read:

  - `{:aoq, :frame_types}` — frame-type byte → `{module, function}`
    handler map, written once at boot from the static frame-type
    registry (compile-time module attribute).
  - `{:aoq, :epochs}` — epoch id → `{key material reference, start
    offset}`, append-only per epoch (old epochs retained for late
    frames); written at boot and only on operator-driven rotation.
    DEMOTED in v3 (R1-I): epoch admission is the closed
    `Smalt.Aoq.Epoch` enum enforced inside the codec, so decode no
    longer consults this table — it survives as a key-material
    registry only.
  - `{:aoq, :arrow_schemas}` — schema id → compiled Arrow schema term
    (in v1 a plain term; the NIF resource form lands with NifHolder),
    written at boot from the schema bundle.

  A table whose key never changes after boot costs one GC-scan-free
  read forever. `boot/1` writes all three keys and then seals them:
  every non-boot mutation path (frame-type registration, epoch
  append, schema put) raises a typed error once the seal is present.
  The only lawful post-boot update is a full `boot/1` re-derive from
  the boot source (which pays the documented global GC scan cost).
  """

  @frame_types %{
    # v3 re-key (R1-I): the retired v2 type byte is gone; the table is
    # keyed by the aoq:StreamType body prefix (landed ontology):
    # 0 = stream-data, 1 = stream-control (epoch rotation), 2 = stream-eos.
    0 => {Smalt.Aoq.Frame, :handle_data},
    1 => {Smalt.Aoq.Frame, :handle_control},
    2 => {Smalt.Aoq.Frame, :handle_eos}
  }

  @epochs %{}

  @arrow_schemas %{}

  @typedoc "Refusal reason carried in the raised error message payload."
  @type sealed_error :: {:aoq_tables_sealed, key :: atom()}

  @doc """
  Writes all three tables from the boot source and seals them.
  Idempotent re-derivation: a second `boot/1` legally overwrites the
  whole map per key (the only lawful mutation class). Options
  override the compile-time registries (test/bundle injection):
  `:frame_types`, `:epochs`, `:arrow_schemas` (maps).
  """
  @spec boot(keyword()) :: :ok
  def boot(opts \\ []) do
    :persistent_term.put({:aoq, :frame_types}, Keyword.get(opts, :frame_types, @frame_types))
    :persistent_term.put({:aoq, :epochs}, Keyword.get(opts, :epochs, @epochs))
    :persistent_term.put({:aoq, :arrow_schemas}, Keyword.get(opts, :arrow_schemas, @arrow_schemas))
    :persistent_term.put({:aoq, :sealed}, System.unique_integer([:monotonic]))
    :ok
  end

  @doc """
  Compile-time Arrow registry fallback (LANE-52, additive): what
  `{:aoq, :arrow_schemas}` holds when the bundle refuses at boot or
  `boot/1` runs with no `:arrow_schemas` opt. Exposed so
  `Smalt.Aoq.Arrow.Boot` can return the SAME map on a loud fallback
  instead of re-deriving its own empty map (one source of truth).
  """
  @spec fallback_arrow_schemas() :: %{term() => term()}
  def fallback_arrow_schemas, do: @arrow_schemas

  @doc "True when the tables have been booted (seal key present)."
  @spec sealed?() :: boolean()
  def sealed? do
    :persistent_term.get({:aoq, :sealed}, nil) != nil
  end

  @doc "Hot read: frame-type byte → `{module, function}` handler map."
  @spec frame_types() :: %{non_neg_integer() => {module(), atom()}}
  def frame_types do
    fetch(:frame_types)
  end

  @doc "Handler for one frame-type byte (raises if the table is unbooted)."
  @spec frame_handler(non_neg_integer()) :: {module(), atom()}
  def frame_handler(type) do
    Map.fetch!(frame_types(), type)
  end

  @doc "Hot read: epoch id → `{key material reference, start offset}` map."
  @spec epochs() :: %{non_neg_integer() => term()}
  def epochs do
    fetch(:epochs)
  end

  @doc "Hot read: schema id → compiled Arrow schema term."
  @spec arrow_schemas() :: %{term() => term()}
  def arrow_schemas do
    fetch(:arrow_schemas)
  end

  @doc """
  Appends an epoch (`{:aoq, :epochs}` is append-only per epoch).
  Refuses with `{:aoq_tables_sealed, :epochs}` after boot — rotation
  is operator-driven and re-derives via a full boot, not this path.
  """
  @spec append_epoch(non_neg_integer(), term()) :: no_return()
  def append_epoch(epoch_id, value) do
    guarded_put(:epochs, fn m -> Map.put(m, epoch_id, value) end)
  end

  @doc "Registers a frame-type handler. Refuses after boot."
  @spec register_frame_type(non_neg_integer(), {module(), atom()}) :: no_return()
  def register_frame_type(type, handler) do
    guarded_put(:frame_types, fn m -> Map.put(m, type, handler) end)
  end

  @doc "Puts a compiled Arrow schema. Refuses after boot."
  @spec put_arrow_schema(term(), term()) :: no_return()
  def put_arrow_schema(schema_id, schema) do
    guarded_put(:arrow_schemas, fn m -> Map.put(m, schema_id, schema) end)
  end

  @doc """
  The narrow lawful post-boot epoch-rotation path (spec §5: any future
  mutation of these tables must re-derive and put the whole map).

  Appends `epoch_id` to the `{:aoq, :epochs}` map and puts the WHOLE
  map in one `:persistent_term.put` — never an incremental write.
  The registry is append-only per epoch: a `epoch_id` not strictly
  greater than every existing epoch id is a regression and is refused
  (old epochs retained for late frames, so overwrite is impossible).

  Returns typed results (never raises):

  - `:ok` — epoch appended, whole map re-put, seal untouched
  - `{:error, :tables_unbooted}` — seal absent (pre-boot rotate)
  - `{:error, {:epoch_regression, epoch_id, max_existing}}`
  """
  @spec rotate_epoch(non_neg_integer(), term()) ::
          :ok | {:error, :tables_unbooted | {:epoch_regression, non_neg_integer(), non_neg_integer()}}
  def rotate_epoch(epoch_id, value) do
    case :persistent_term.get({:aoq, :sealed}, nil) do
      nil ->
        {:error, :tables_unbooted}

      _seal ->
        epochs = :persistent_term.get({:aoq, :epochs})

        max_existing =
          epochs |> Map.keys() |> case do
            [] -> nil
            keys -> Enum.max(keys)
          end

        if max_existing != nil and epoch_id <= max_existing do
          {:error, {:epoch_regression, epoch_id, max_existing}}
        else
          # Lawful mutation class: re-derive the whole map, one put.
          :persistent_term.put({:aoq, :epochs}, Map.put(epochs, epoch_id, value))
          :ok
        end
    end
  end

  # ── internals ──────────────────────────────────────────────────────

  defp fetch(name) do
    :persistent_term.get({:aoq, name})
  end

  defp guarded_put(_name, _fun) do
    case :persistent_term.get({:aoq, :sealed}, nil) do
      nil ->
        # Unbooted: incremental mutation before boot would create a
        # partial table; the only lawful path is a full boot.
        raise ArgumentError, "AOQ tables not booted; call Smalt.Aoq.Tables.boot/1 first"

      _seal ->
        # Post-boot mutation refusal (raise, never silently write):
        # the only lawful update is a full re-derivation via boot/1.
        raise ArgumentError,
              "AOQ table sealed at boot (post-boot write refused); " <>
                "re-derive via Smalt.Aoq.Tables.boot/1"
    end
  end
end

defmodule Smalt.Aoq.Epoch do
  @moduledoc """
  Closed `aoq:Epoch` key-epoch enum (landed ontology
  `ggen-marketplace/packs/aoq-pack/ontology.ttl`, u16 wire value at
  header offset 6) — the Elixir twin of cgap-aoq's `header::Epoch`.

  - `:genesis` = 0 — first epoch; `key_id 0` is valid only here
  - `:rotated_1` = 1 — first key rotation
  - `:rotated_2` = 2 — second key rotation
  - `:retired` = 65_535 — reserved read-only sentinel (u16 max):
    admits on decode, never lawful on a newly written frame
    (`to_wire/1` refuses it)
  """

  @typedoc "One of the four closed `aoq:Epoch` values."
  @type t :: :genesis | :rotated_1 | :rotated_2 | :retired

  @typedoc "Raw u16 wire value carried in the header."
  @type raw :: 0 | 1 | 2 | 65_535

  @wire_values %{
    genesis: 0,
    rotated_1: 1,
    rotated_2: 2,
    retired: 65_535
  }

  @enum_raws [0, 1, 2, 65_535]

  @doc "Wire u16 value for an epoch atom."
  @spec to_wire(t()) :: raw()
  def to_wire(epoch), do: Map.fetch!(@wire_values, epoch)

  @doc """
  Wire value for encode paths: refuses `:retired` — the retirement
  sentinel is read-only; a newly written frame must never carry it.
  """
  @spec to_wire_for_encode(t()) :: {:ok, raw()} | {:error, :retired_epoch_not_encodable}
  def to_wire_for_encode(:retired), do: {:error, :retired_epoch_not_encodable}
  def to_wire_for_encode(epoch), do: {:ok, to_wire(epoch)}

  @doc "Epoch atom for a raw wire value; `{:error, {:unknown_epoch, raw}}` otherwise."
  @spec from_wire(non_neg_integer()) :: {:ok, t()} | {:error, {:unknown_epoch, non_neg_integer()}}
  def from_wire(raw) when raw in @enum_raws, do: {:ok, atom_for(raw)}
  def from_wire(raw), do: {:error, {:unknown_epoch, raw}}

  @doc "Guard-friendly: `true` when `raw` is one of the closed enum wire values."
  @spec valid_raw?(non_neg_integer()) :: boolean()
  def valid_raw?(raw) when raw in @enum_raws, do: true
  def valid_raw?(_), do: false

  @doc "True when the raw value is the read-only `:retired` sentinel (u16 max)."
  @spec retired?(non_neg_integer()) :: boolean()
  def retired?(65_535), do: true
  def retired?(_), do: false

  # Guard-friendly helper clauses behind from_wire/1.
  defp atom_for(0), do: :genesis
  defp atom_for(1), do: :rotated_1
  defp atom_for(2), do: :rotated_2
  defp atom_for(65_535), do: :retired
end
