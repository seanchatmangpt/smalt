defmodule Smalt.Storage.AOD do
  @moduledoc """
  Binary writer, reader, and envelope inspector for `.aod` (Append-Only Data /
  String-Stripped) streams and files.

  Supports three cohesive capabilities:

  1. **Canonical Arcus `AOD0` fixed 64-byte little-endian records (`flags = 0`)**:
     64-byte LE header followed by `N` 64-byte LE `Record` entries whose string
     fields are stripped into deterministic `uint32` IDs via `StringTable`, with
     the header bound to the table's SHA-256 `TableDigest`. Byte-for-byte
     compatible with `arcus/internal/aod/aod.go`.
  2. **Dynamic KV-map string-stripped records (`AOD0`, backwards-compatible)**:
     64-byte LE header followed by `N` string-stripped KV-map records for
     existing Smalt callers (`Stage2QLever`, `AzureTen`, `CGAP.Bridge`).
  3. **FMAM / `affidavit-core` `0x9F1AC401` sealed zero-string envelopes**:
     Format identification (`identify_format/1`) and OTP `:crypto.hash(:sha512, ...)`
     (leading 32-byte slot digest for the legacy 416B format) envelope inspection
     (`inspect_envelope/1`), refusing truncated envelopes
     (`< 416` bytes), 4-byte printable ASCII runs, invalid trailer offsets,
     non-zero reserved/padding bytes, and digest/seal mismatches.
  """

  import Bitwise
  require Logger

  @magic "AOD0"
  @affidavit_magic <<0x9F, 0x1A, 0xC4, 0x01>>
  @header_size 64
  @record_size 64
  @affidavit_shadow_size 352
  @affidavit_min_size 416
  @affidavit_dir_entry_size 32
  @affidavit_seal_domain "affidavit-core/aod/v1\0seal"
  @aod_ontology_domain "fmam-aod-ontology-v26.11.19"
  @aod_root_search_limit 1_000_000
  @aod_salt_limit 10_000

  @version 1
  @flag_fixed64 0
  @flag_kv_map 1
  @reserved <<0::96>>
  @max_record_count 16_777_216

  @tag_nil 0
  @tag_bool 1
  @tag_int 2
  @tag_float 3

  defmodule StringTable do
    @moduledoc """
    Deterministic UTF-8 string interning table matching Arcus `aod.StringTable`.
    ID `0` is strictly reserved for the empty string `""`.
    """

    defstruct str_to_id: %{"" => 0}, id_to_str: %{0 => ""}

    @type t :: %__MODULE__{
            str_to_id: %{optional(String.t()) => non_neg_integer()},
            id_to_str: %{optional(non_neg_integer()) => String.t()}
          }
  end

  defmodule Record do
    @moduledoc """
    Canonical 64-byte little-endian string-stripped binary record matching Arcus `aod.Record`.
    """

    defstruct entity_id: 0,
              metric_id: 0,
              tag_id: 0,
              flags: 0,
              timestamp: 0,
              value: 0.0,
              seq: 0,
              aux: <<0::192>>

    @type t :: %__MODULE__{
            entity_id: non_neg_integer(),
            metric_id: non_neg_integer(),
            tag_id: non_neg_integer(),
            flags: non_neg_integer(),
            timestamp: integer(),
            value: float() | {:non_finite, non_neg_integer()},
            seq: non_neg_integer(),
            aux: <<_::192>>
          }
  end

  defmodule NamedRecord do
    @moduledoc """
    Pre-stripping / post-hydration representation of an `AOD.Record` matching Arcus `aod.NamedRecord`.
    """

    defstruct entity: "",
              metric: "",
              tag: "",
              flags: 0,
              timestamp: 0,
              value: 0.0,
              seq: 0,
              aux: <<0::192>>

    @type t :: %__MODULE__{
            entity: String.t(),
            metric: String.t(),
            tag: String.t(),
            flags: non_neg_integer(),
            timestamp: integer(),
            value: float() | {:non_finite, non_neg_integer()},
            seq: non_neg_integer(),
            aux: <<_::192>>
          }
  end

  # --- StringTable API ---

  @doc "Creates a new `StringTable` with ID `0` bound to `\"\"`."
  @spec new_string_table() :: StringTable.t()
  def new_string_table, do: %StringTable{}

  @doc """
  Interns `string` into `table`, returning `{updated_table, id}`.
  Unseen strings are assigned sequential `uint32` IDs starting at `1`.
  """
  @spec intern(StringTable.t(), String.t()) :: {StringTable.t(), non_neg_integer()}
  def intern(%StringTable{} = table, string) when is_binary(string) do
    case Map.fetch(table.str_to_id, string) do
      {:ok, id} ->
        {table, id}

      :error ->
        id = map_size(table.str_to_id)

        updated = %StringTable{
          table
          | str_to_id: Map.put(table.str_to_id, string, id),
            id_to_str: Map.put(table.id_to_str, id, string)
        }

        {updated, id}
    end
  end

  @doc "Resolves `id` in `table`, returning `{:ok, string}` or `:error`."
  @spec resolve(StringTable.t(), non_neg_integer()) :: {:ok, String.t()} | :error
  def resolve(%StringTable{} = table, id) when is_integer(id) and id >= 0 do
    Map.fetch(table.id_to_str, id)
  end

  def resolve(%StringTable{}, _id), do: :error

  @doc "Returns all interned strings in deterministic ID order (`0..N-1`)."
  @spec string_table_entries(StringTable.t()) :: [String.t()]
  def string_table_entries(%StringTable{id_to_str: id_to_str}) do
    count = map_size(id_to_str)

    if count == 0 do
      []
    else
      for id <- 0..(count - 1), do: Map.fetch!(id_to_str, id)
    end
  end

  @doc """
  Computes the canonical SHA-256 `TableDigest` over a `StringTable` or list of
  interned strings, matching Arcus's `StringTable.Digest()` (`uint32-little len || utf8 bytes`).
  Defaults to `[""]` (ID 0 reserved for the empty string).
  """
  @spec table_digest(StringTable.t() | [String.t()]) :: <<_::256>>
  def table_digest(table_or_strings \\ [""])

  def table_digest(%StringTable{} = table) do
    table |> string_table_entries() |> table_digest()
  end

  def table_digest(strings) when is_list(strings) do
    iodata =
      Enum.map(strings, fn s when is_binary(s) ->
        [<<byte_size(s)::unsigned-32-little>>, s]
      end)

    :crypto.hash(:sha256, iodata)
  end

  # --- Format Identification & Envelope Inspection ---

  @doc """
  Identifies whether `bin` is a valid `"AOD0"` stream (`>= 64` bytes) or a
  zero-string FMAM / `affidavit-core` `0x9F1AC401` envelope (`>= 416` bytes,
  free of 4-byte printable ASCII runs).
  """
  @spec identify_format(binary()) ::
          {:ok, :aod0_stream | :fmam_affidavit}
          | {:error, :truncated | :invalid_magic | :printable_ascii_run}
  def identify_format(bin) when not is_binary(bin), do: {:error, :invalid_magic}
  def identify_format(bin) when byte_size(bin) < 4, do: {:error, :truncated}

  def identify_format(<<@magic, _rest::binary>> = bin) do
    if byte_size(bin) < @header_size do
      {:error, :truncated}
    else
      {:ok, :aod0_stream}
    end
  end

  def identify_format(<<@affidavit_magic, _rest::binary>> = bin) do
    cond do
      byte_size(bin) < @affidavit_min_size -> {:error, :truncated}
      has_ascii_run_4?(bin) -> {:error, :printable_ascii_run}
      true -> {:ok, :fmam_affidavit}
    end
  end

  def identify_format(_bin), do: {:error, :invalid_magic}

  @doc """
  Validates and inspects either an `AOD0` stream or a `0x9F1AC401` FMAM /
  `affidavit-core` sealed zero-string envelope.
  """
  @spec inspect_envelope(binary()) :: {:ok, map()} | {:error, term()}
  def inspect_envelope(bin) when is_binary(bin) do
    case identify_format(bin) do
      {:ok, :aod0_stream} ->
        with {:ok, decoded} <- decode(bin) do
          {:ok,
           %{
             format: :aod0_stream,
             magic: decoded.magic,
             version: decoded.version,
             flags: decoded.flags,
             record_count: decoded.record_count,
             table_digest: decoded.table_digest,
             payload_crc32: decoded.payload_crc32,
             record_format: decoded.format,
             byte_size: byte_size(bin)
           }}
        end

      {:ok, :fmam_affidavit} ->
        verify_affidavit_envelope(bin)

      {:error, _} = err ->
        err
    end
  end

  def inspect_envelope(_), do: {:error, :invalid_magic}

  # --- Canonical Arcus Fixed-64B & Named API ---

  @doc """
  Encodes canonical Arcus 64-byte little-endian `Record` structs (or maps with
  matching keys) into an `AOD0` stream with `flags = 0`.
  """
  @spec encode_fixed([Record.t() | map()], keyword()) :: {:ok, binary()} | {:error, term()}
  def encode_fixed(records, opts \\ [])

  def encode_fixed(records, opts) when is_list(records) and is_list(opts) do
    record_count = length(records)

    if record_count > @max_record_count do
      {:error, :record_count_exceeded}
    else
      digest = resolve_digest_opt(opts)

      with {:ok, encoded_records} <- encode_fixed_records(records, []) do
        payload = IO.iodata_to_binary(encoded_records)
        {:ok, build_aod0_stream(@flag_fixed64, record_count, digest, payload)}
      end
    end
  end

  def encode_fixed(_, _), do: {:error, :invalid_records}

  @doc """
  Decodes an `AOD0` binary strictly as canonical Arcus 64-byte LE `Record` structs.
  """
  @spec decode_fixed(binary()) :: {:ok, map()} | {:error, term()}
  def decode_fixed(
        <<@magic, version::unsigned-16-little, flags::unsigned-16-little,
          record_count::unsigned-64-little, table_digest::binary-size(32),
          payload_crc32::unsigned-32-little, reserved::binary-size(12), rest::binary>>
      ) do
    cond do
      version != @version ->
        {:error, :unsupported_version}

      flags != @flag_fixed64 ->
        {:error, {:unsupported_flags, flags}}

      reserved != @reserved ->
        {:error, :non_zero_reserved}

      record_count > @max_record_count ->
        {:error, :record_count_exceeded}

      true ->
        expected_len = record_count * @record_size
        actual_len = byte_size(rest)

        cond do
          actual_len < expected_len ->
            {:error, :truncated}

          actual_len > expected_len ->
            {:error, :unaligned_input}

          :erlang.crc32(rest) != payload_crc32 ->
            {:error, :checksum_mismatch}

          true ->
            {:ok, records} = decode_fixed_records(rest, record_count, [])

            {:ok,
             %{
               magic: @magic,
               version: version,
               flags: flags,
               record_count: record_count,
               table_digest: table_digest,
               payload_crc32: payload_crc32,
               format: :fixed64,
               records: records
             }}
        end
    end
  end

  def decode_fixed(<<magic::binary-size(4), _rest::binary>>) when magic != @magic,
    do: {:error, :invalid_magic}

  def decode_fixed(bin) when is_binary(bin) and byte_size(bin) < @header_size,
    do: {:error, :truncated}

  def decode_fixed(_), do: {:error, :invalid_magic}

  @doc """
  Interns `entity`, `metric`, and `tag` strings from each `NamedRecord` (or map)
  into `table` in exact Arcus order (`entity`, `metric`, `tag`) and encodes a
  canonical 64-byte LE `AOD0` stream bound to the resulting `StringTable` digest.

  Returns `{:ok, binary, updated_table}`.
  """
  @spec encode_named(
          StringTable.t() | [NamedRecord.t() | map()],
          [NamedRecord.t() | map()] | keyword()
        ) ::
          {:ok, binary(), StringTable.t()} | {:error, term()}
  def encode_named(table_or_records, records_or_opts \\ [])

  def encode_named(%StringTable{} = table, records) when is_list(records) do
    with {:ok, updated_table, fixed_records} <- intern_named_records(records, table, []),
         {:ok, bin} <- encode_fixed(fixed_records, table_digest: table_digest(updated_table)) do
      {:ok, bin, updated_table}
    end
  end

  def encode_named(records, opts) when is_list(records) and is_list(opts) do
    table = Keyword.get(opts, :string_table, new_string_table())
    encode_named(table, records)
  end

  def encode_named(_, _), do: {:error, :invalid_records}

  @doc """
  Decodes a canonical 64-byte LE `AOD0` stream, verifies `table_digest` against
  `table`, and resolves `entity_id`, `metric_id`, and `tag_id` into `NamedRecord`
  structs.
  """
  @spec decode_named(binary(), StringTable.t()) :: {:ok, map()} | {:error, term()}
  def decode_named(bin, %StringTable{} = table) when is_binary(bin) do
    with {:ok, decoded} <- decode_fixed(bin) do
      if decoded.table_digest != table_digest(table) do
        {:error, :table_digest_mismatch}
      else
        case resolve_named_records(decoded.records, table, []) do
          {:ok, named_records} -> {:ok, %{decoded | records: named_records}}
          {:error, _} = err -> err
        end
      end
    end
  end

  def decode_named(_, _), do: {:error, :invalid_arguments}

  # --- Existing Backwards-Compatible Smalt API ---

  @doc """
  Strips all string (binary) values from a record map, retaining only
  non-string scalar fields (`nil`, boolean, integer, float).
  """
  @spec strip_strings(map()) :: map()
  def strip_strings(record) when is_map(record) do
    for {k, v} <- record, not is_binary(v), into: %{} do
      {to_string(k), v}
    end
  end

  @doc """
  Encodes a list of record maps (or `AOD.Record` structs) into an `AOD0` binary
  with a 64-byte little-endian header, SHA-256 `table_digest`, and IEEE CRC-32
  `payload_crc32`.
  """
  @spec encode([map()], keyword()) :: {:ok, binary()} | {:error, term()}
  def encode(records, opts \\ [])

  def encode(records, opts) when is_list(records) and is_list(opts) do
    cond do
      Keyword.get(opts, :format) == :fixed64 ->
        encode_fixed(records, opts)

      match?([%Record{} | _], records) ->
        encode_fixed(records, opts)

      records == [] and Keyword.get(opts, :flags) == @flag_fixed64 ->
        encode_fixed([], opts)

      length(records) > @max_record_count ->
        {:error, :record_count_exceeded}

      true ->
        flags = Keyword.get(opts, :flags, @flag_kv_map)

        if flags != @flag_kv_map do
          {:error, {:unsupported_flags, flags}}
        else
          digest = resolve_digest_opt(opts)

          with {:ok, encoded_records} <- encode_kv_records(records, []) do
            payload = IO.iodata_to_binary(encoded_records)
            {:ok, build_aod0_stream(@flag_kv_map, length(records), digest, payload)}
          end
        end
    end
  end

  def encode(_, _), do: {:error, :invalid_records}

  @doc """
  Decodes an `AOD0` binary into its 64-byte header metadata and list of
  records, validating magic, version, flags, zeroed reserved bytes, bounded
  record count, and IEEE CRC-32.
  """
  @spec decode(binary()) :: {:ok, map()} | {:error, term()}
  def decode(
        <<@magic, version::unsigned-16-little, flags::unsigned-16-little,
          record_count::unsigned-64-little, table_digest::binary-size(32),
          payload_crc32::unsigned-32-little, reserved::binary-size(12), rest::binary>>
      ) do
    cond do
      version != @version ->
        {:error, :unsupported_version}

      flags not in [@flag_fixed64, @flag_kv_map] ->
        {:error, {:unsupported_flags, flags}}

      reserved != @reserved ->
        {:error, :non_zero_reserved}

      record_count > @max_record_count ->
        {:error, :record_count_exceeded}

      :erlang.crc32(rest) != payload_crc32 ->
        {:error, :checksum_mismatch}

      true ->
        decode_payload(
          flags,
          version,
          record_count,
          table_digest,
          payload_crc32,
          rest
        )
    end
  end

  def decode(<<magic::binary-size(4), _rest::binary>>) when magic != @magic,
    do: {:error, :invalid_magic}

  def decode(bin) when is_binary(bin) and byte_size(bin) < @header_size, do: {:error, :truncated}
  def decode(bin) when is_binary(bin), do: {:error, :invalid_magic}
  def decode(_), do: {:error, :invalid_magic}

  @doc """
  Atomically writes records to an `.aod` file on disk using a sibling temporary
  file, `:file.sync/1`, and `File.rename/2` (cleaning up on failure).
  """
  @spec write_file(Path.t(), [map()], keyword()) :: :ok | {:error, term()}
  def write_file(path, records, opts \\ []) when is_binary(path) and is_list(records) do
    with {:ok, bin} <- encode(records, opts) do
      atomic_write(path, bin)
    end
  end

  @doc "Reads and decodes an `.aod` file from disk."
  @spec read_file(Path.t()) :: {:ok, map()} | {:error, term()}
  def read_file(path) when is_binary(path) do
    with {:ok, bin} <- File.read(path) do
      decode(bin)
    end
  end

  # --- Header & Atomic File Helpers ---

  defp resolve_digest_opt(opts) do
    cond do
      is_binary(opts[:table_digest]) and byte_size(opts[:table_digest]) == 32 ->
        opts[:table_digest]

      match?(%StringTable{}, opts[:string_table]) ->
        table_digest(opts[:string_table])

      is_list(opts[:string_table]) ->
        table_digest(opts[:string_table])

      true ->
        table_digest([""])
    end
  end

  defp build_aod0_stream(flags, record_count, digest, payload) do
    crc32 = :erlang.crc32(payload)

    header =
      <<@magic, @version::unsigned-16-little, flags::unsigned-16-little,
        record_count::unsigned-64-little, digest::binary-size(32), crc32::unsigned-32-little,
        @reserved::binary>>

    <<header::binary-size(@header_size), payload::binary>>
  end

  @doc """
  Atomically writes `bin` to `path` on disk using a PID-unique sibling temporary
  file (`O_EXCL`), `:file.sync/1`, `File.rename/2`, and `sync_dir/1`.
  """
  @spec atomic_write(Path.t(), binary()) :: :ok | {:error, term()}
  def atomic_write(path, bin) when is_binary(path) and is_binary(bin) do
    tmp_path = "#{path}.tmp-#{System.pid()}-#{System.unique_integer([:positive, :monotonic])}"

    result =
      try do
        with {:ok, fd} <- :file.open(tmp_path, [:write, :binary, :raw, :exclusive]),
             :ok <- write_sync_close(fd, bin),
             :ok <- File.rename(tmp_path, path) do
          case sync_dir(Path.dirname(path)) do
            :ok ->
              :ok

            {:error, reason} ->
              Logger.warning(
                "Smalt.Storage.AOD: sync_dir failed after rename for #{path}: #{inspect(reason)}"
              )

              :ok
          end
        end
      catch
        kind, reason ->
          cleanup_tmp(tmp_path)
          :erlang.raise(kind, reason, __STACKTRACE__)
      end

    case result do
      :ok ->
        :ok

      {:error, _} = err ->
        cleanup_tmp(tmp_path)
        err
    end
  end

  defp cleanup_tmp(tmp_path) do
    case File.rm(tmp_path) do
      :ok ->
        :ok

      {:error, :enoent} ->
        :ok

      {:error, reason} ->
        Logger.warning("Smalt.Storage.AOD: failed to remove temp file #{tmp_path}: #{inspect(reason)}")
        :ok
    end
  end

  @doc false
  def sync_dir(dir) when is_binary(dir) do
    case :file.open(String.to_charlist(dir), [:read, :raw, :directory]) do
      {:ok, fd} ->
        sync_res = :file.sync(fd)
        close_res = :file.close(fd)

        case sync_res do
          :ok ->
            case close_res do
              :ok ->
                :ok

              {:error, reason} ->
                Logger.warning("Smalt.Storage.AOD: close after sync_dir failed for #{dir}: #{inspect(reason)}")
                {:error, reason}
            end

          {:error, reason} ->
            Logger.warning("Smalt.Storage.AOD: sync_dir failed for #{dir}: #{inspect(reason)}")
            {:error, reason}
        end

      {:error, reason} ->
        Logger.warning("Smalt.Storage.AOD: open for sync_dir failed for #{dir}: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp write_sync_close(fd, bin) do
    write_result =
      with :ok <- :file.write(fd, bin) do
        :file.sync(fd)
      end

    close_result = :file.close(fd)

    case write_result do
      :ok -> close_result
      {:error, _} = err -> err
    end
  end

  # --- Payload Dispatch ---

  defp decode_payload(@flag_kv_map, version, record_count, table_digest, payload_crc32, rest) do
    case decode_kv_records(rest, record_count, []) do
      {:ok, records, <<>>} ->
        {:ok,
         %{
           magic: @magic,
           version: version,
           flags: @flag_kv_map,
           record_count: record_count,
           table_digest: table_digest,
           payload_crc32: payload_crc32,
           format: :kv_map,
           records: records
         }}

      {:ok, _records, _trailing} ->
        {:error, :corrupt_record}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp decode_payload(@flag_fixed64, version, record_count, table_digest, payload_crc32, rest) do
    expected_len = record_count * @record_size
    actual_len = byte_size(rest)

    cond do
      actual_len < expected_len ->
        {:error, :truncated}

      actual_len > expected_len ->
        {:error, :unaligned_input}

      true ->
        {:ok, records} = decode_fixed_records(rest, record_count, [])

        {:ok,
         %{
           magic: @magic,
           version: version,
           flags: @flag_fixed64,
           record_count: record_count,
           table_digest: table_digest,
           payload_crc32: payload_crc32,
           format: :fixed64,
           records: records
         }}
    end
  end

  # --- Fixed-64B Record Encoding / Decoding ---

  defp encode_fixed_records([], acc), do: {:ok, Enum.reverse(acc)}

  defp encode_fixed_records([rec | rest], acc) when is_map(rec) do
    with {:ok, bin} <- encode_one_fixed_record(rec) do
      encode_fixed_records(rest, [bin | acc])
    end
  end

  defp encode_fixed_records(_, _acc), do: {:error, :invalid_record}

  defp encode_one_fixed_record(rec) do
    entity_id = Map.get(rec, :entity_id, 0)
    metric_id = Map.get(rec, :metric_id, 0)
    tag_id = Map.get(rec, :tag_id, 0)
    flags = Map.get(rec, :flags, 0)
    timestamp = Map.get(rec, :timestamp, 0)
    value = Map.get(rec, :value, 0.0)
    seq = Map.get(rec, :seq, 0)
    aux = Map.get(rec, :aux, <<0::192>>)

    with true <-
           valid_u32?(entity_id) and valid_u32?(metric_id) and valid_u32?(tag_id) and
             valid_u32?(flags),
         true <- valid_i64?(timestamp) and valid_u64?(seq),
         {:ok, value_bits} <- encode_float64_le(value),
         true <- is_binary(aux) and byte_size(aux) == 24 do
      {:ok,
       <<entity_id::unsigned-32-little, metric_id::unsigned-32-little, tag_id::unsigned-32-little,
         flags::unsigned-32-little, timestamp::signed-64-little, value_bits::binary-size(8),
         seq::unsigned-64-little, aux::binary-size(24)>>}
    else
      false -> {:error, :invalid_record}
      {:error, _} = err -> err
    end
  end

  defp valid_u32?(v), do: is_integer(v) and v >= 0 and v <= 0xFFFF_FFFF
  defp valid_u64?(v), do: is_integer(v) and v >= 0 and v <= 0xFFFF_FFFF_FFFF_FFFF

  defp valid_i64?(v),
    do: is_integer(v) and v >= -0x8000_0000_0000_0000 and v <= 0x7FFF_FFFF_FFFF_FFFF

  defp encode_float64_le(v) when is_float(v), do: {:ok, <<v::float-64-little>>}
  defp encode_float64_le(v) when is_integer(v), do: {:ok, <<v * 1.0::float-64-little>>}

  defp encode_float64_le({:non_finite, bits})
       when is_integer(bits) and bits >= 0 and bits <= 0xFFFF_FFFF_FFFF_FFFF,
       do: {:ok, <<bits::unsigned-64-little>>}

  defp encode_float64_le(_), do: {:error, :invalid_record}

  defp decode_fixed_records(<<>>, 0, acc), do: {:ok, Enum.reverse(acc)}

  defp decode_fixed_records(
         <<entity_id::unsigned-32-little, metric_id::unsigned-32-little,
           tag_id::unsigned-32-little, flags::unsigned-32-little, timestamp::signed-64-little,
           value_bits::binary-size(8), seq::unsigned-64-little, aux::binary-size(24),
           rest::binary>>,
         remaining,
         acc
       )
       when remaining > 0 do
    value =
      case value_bits do
        <<f::float-64-little>> -> f
        <<bits::unsigned-64-little>> -> {:non_finite, bits}
      end

    rec = %Record{
      entity_id: entity_id,
      metric_id: metric_id,
      tag_id: tag_id,
      flags: flags,
      timestamp: timestamp,
      value: value,
      seq: seq,
      aux: aux
    }

    decode_fixed_records(rest, remaining - 1, [rec | acc])
  end

  # --- NamedRecord Interning & Hydration ---

  defp intern_named_records([], table, acc), do: {:ok, table, Enum.reverse(acc)}

  defp intern_named_records([rec | rest], table, acc) when is_map(rec) do
    entity = Map.get(rec, :entity, "")
    metric = Map.get(rec, :metric, "")
    tag = Map.get(rec, :tag, "")

    if is_binary(entity) and is_binary(metric) and is_binary(tag) do
      {table, entity_id} = intern(table, entity)
      {table, metric_id} = intern(table, metric)
      {table, tag_id} = intern(table, tag)

      fixed = %Record{
        entity_id: entity_id,
        metric_id: metric_id,
        tag_id: tag_id,
        flags: Map.get(rec, :flags, 0),
        timestamp: Map.get(rec, :timestamp, 0),
        value: Map.get(rec, :value, 0.0),
        seq: Map.get(rec, :seq, 0),
        aux: Map.get(rec, :aux, <<0::192>>)
      }

      intern_named_records(rest, table, [fixed | acc])
    else
      {:error, :invalid_record}
    end
  end

  defp intern_named_records(_, _table, _acc), do: {:error, :invalid_record}

  defp resolve_named_records([], _table, acc), do: {:ok, Enum.reverse(acc)}

  defp resolve_named_records([%Record{} = rec | rest], table, acc) do
    with {:ok, entity} <- resolve(table, rec.entity_id),
         {:ok, metric} <- resolve(table, rec.metric_id),
         {:ok, tag} <- resolve(table, rec.tag_id) do
      named = %NamedRecord{
        entity: entity,
        metric: metric,
        tag: tag,
        flags: rec.flags,
        timestamp: rec.timestamp,
        value: rec.value,
        seq: rec.seq,
        aux: rec.aux
      }

      resolve_named_records(rest, table, [named | acc])
    else
      :error -> {:error, :unknown_string_id}
    end
  end

  # --- KV-Map Encoding / Decoding (Backwards-Compatible Smalt Format) ---

  defp encode_kv_records([], acc), do: {:ok, Enum.reverse(acc)}

  defp encode_kv_records([rec | rest], acc) when is_map(rec) do
    stripped = strip_strings(rec)
    sorted_fields = stripped |> Enum.sort_by(fn {k, _} -> k end)

    with {:ok, field_bins} <- encode_kv_fields(sorted_fields, []) do
      rec_bin = [<<length(sorted_fields)::unsigned-16-big>> | field_bins]
      encode_kv_records(rest, [rec_bin | acc])
    end
  end

  defp encode_kv_records(_, _acc), do: {:error, :invalid_record}

  defp encode_kv_fields([], acc), do: {:ok, Enum.reverse(acc)}

  defp encode_kv_fields([{k, v} | rest], acc) do
    with {:ok, val_bin} <- encode_kv_value(v) do
      entry = <<byte_size(k)::unsigned-16-big, k::binary, val_bin::binary>>
      encode_kv_fields(rest, [entry | acc])
    end
  end

  defp encode_kv_value(nil), do: {:ok, <<@tag_nil>>}
  defp encode_kv_value(true), do: {:ok, <<@tag_bool, 1>>}
  defp encode_kv_value(false), do: {:ok, <<@tag_bool, 0>>}
  defp encode_kv_value(v) when is_integer(v), do: {:ok, <<@tag_int, v::signed-64-big>>}
  defp encode_kv_value(v) when is_float(v), do: {:ok, <<@tag_float, v::float-64-big>>}
  defp encode_kv_value(other), do: {:error, {:unsupported_value_type, other}}

  defp decode_kv_records(rest, 0, acc), do: {:ok, Enum.reverse(acc), rest}

  defp decode_kv_records(<<field_count::unsigned-16-big, rest::binary>>, remaining, acc) do
    case decode_kv_fields(rest, field_count, %{}) do
      {:ok, map, next_rest} ->
        decode_kv_records(next_rest, remaining - 1, [map | acc])

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp decode_kv_records(_, _remaining, _acc), do: {:error, :truncated}

  defp decode_kv_fields(rest, 0, acc), do: {:ok, acc, rest}

  defp decode_kv_fields(
         <<key_len::unsigned-16-big, key::binary-size(key_len), rest::binary>>,
         remaining,
         acc
       ) do
    case decode_kv_value(rest) do
      {:ok, val, next_rest} ->
        decode_kv_fields(next_rest, remaining - 1, Map.put(acc, key, val))

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp decode_kv_fields(_, _remaining, _acc), do: {:error, :truncated}

  defp decode_kv_value(<<@tag_nil, rest::binary>>), do: {:ok, nil, rest}
  defp decode_kv_value(<<@tag_bool, 1, rest::binary>>), do: {:ok, true, rest}
  defp decode_kv_value(<<@tag_bool, 0, rest::binary>>), do: {:ok, false, rest}
  defp decode_kv_value(<<@tag_int, v::signed-64-big, rest::binary>>), do: {:ok, v, rest}
  defp decode_kv_value(<<@tag_float, v::float-64-big, rest::binary>>), do: {:ok, v, rest}
  defp decode_kv_value(<<>>), do: {:error, :truncated}
  defp decode_kv_value(_), do: {:error, :corrupt_record}

  # --- FMAM / affidavit-core 0x9F1AC401 Trust Root, Sealing & Verification ---

  @doc """
  Computes the deterministic FMAM `.aod` trust root (leading 32 bytes of
  `SHA-512("fmam-aod-ontology-v26.11.19" || counter_le)` for the smallest
  counter in `0..999_999` whose 64-byte `AodHeader` has zero 4-byte printable
  ASCII runs). Note: legacy 416B `0x9F1AC401` envelope slot is 32 bytes; full
  64-byte SHA-512 is used on ABI v2 paths.
  """
  @spec aod_trust_root() :: <<_::256>>
  def aod_trust_root do
    key = {__MODULE__, :aod_trust_root}

    case :persistent_term.get(key, :undefined) do
      :undefined ->
        root = compute_aod_trust_root()
        :persistent_term.put(key, root)
        root

      root ->
        root
    end
  end

  defp compute_aod_trust_root do
    Enum.find_value(0..(@aod_root_search_limit - 1), fn counter ->
      candidate = sha512_prefix32(@aod_ontology_domain <> <<counter::unsigned-32-little>>)

      header =
        <<@affidavit_magic, 0::unsigned-32-little, 0::unsigned-64-little, 0::unsigned-32-little,
          0::unsigned-32-little, candidate::binary-size(32), @header_size::unsigned-64-little>>

      if not has_ascii_run_4?(header), do: candidate
    end) || raise("exhausted aod_trust_root search")
  end

  @doc """
  Seals `buffers` (`[binary()]`) into a canonical Layer-2 `0x9F1AC401` `.aod`
  envelope matching `affidavit-core::seal_aod` and `fmam-core` `0x0505`
  byte-for-byte, with zero 4-byte printable ASCII runs anywhere in the output.
  """
  @spec seal_affidavit([binary()], keyword()) :: {:ok, binary()} | {:error, term()}
  def seal_affidavit(buffers \\ [], opts \\ [])

  def seal_affidavit(buffers, opts) when is_list(buffers) and is_list(opts) do
    if not Enum.all?(buffers, &is_binary/1) do
      {:error, :invalid_buffers}
    else
      ontology_hash = Keyword.get_lazy(opts, :ontology_hash, &aod_trust_root/0)
      folded_receipt = Keyword.get(opts, :folded_receipt, <<0::256>>)
      pinned_row_count = Keyword.get(opts, :row_count)
      pinned_epoch = Keyword.get(opts, :lease_epoch)
      pinned_nullifier = Keyword.get(opts, :lease_nullifier)

      cond do
        not (is_binary(ontology_hash) and byte_size(ontology_hash) == 32) ->
          {:error, :invalid_ontology_hash}

        not (is_binary(folded_receipt) and byte_size(folded_receipt) == 32) ->
          {:error, :invalid_folded_receipt}

        not (is_nil(pinned_row_count) or (is_integer(pinned_row_count) and pinned_row_count >= 0)) ->
          {:error, :invalid_row_count}

        not (is_nil(pinned_epoch) or (is_integer(pinned_epoch) and pinned_epoch >= 0)) ->
          {:error, :invalid_lease_epoch}

        not (is_nil(pinned_nullifier) or
                 (is_binary(pinned_nullifier) and byte_size(pinned_nullifier) == 32)) ->
          {:error, :invalid_lease_nullifier}

        true ->
          seal_affidavit_search(
            buffers,
            ontology_hash,
            folded_receipt,
            pinned_row_count,
            pinned_epoch,
            pinned_nullifier
          )
      end
    end
  end

  def seal_affidavit(_, _), do: {:error, :invalid_arguments}

  defp seal_affidavit_search(
         buffers,
         ontology_hash,
         folded_receipt,
         pinned_row_count,
         pinned_epoch,
         pinned_nullifier
       ) do
    fixed_all? =
      not is_nil(pinned_row_count) and not is_nil(pinned_epoch) and not is_nil(pinned_nullifier)

    max_tries = if fixed_all?, do: 1, else: @aod_salt_limit

    Enum.reduce_while(0..(max_tries - 1), {:error, :printable_ascii_run}, fn salt, _acc ->
      row_count = pinned_row_count || salt
      lease_epoch = pinned_epoch || bor(System.os_time(:nanosecond) + salt, 0x8080_8080_8080_8080)
      lease_nullifier = pinned_nullifier || :crypto.strong_rand_bytes(32)

      envelope =
        build_affidavit_envelope(
          buffers,
          ontology_hash,
          row_count,
          lease_epoch,
          lease_nullifier,
          folded_receipt
        )

      if has_ascii_run_4?(envelope) do
        {:cont, {:error, :printable_ascii_run}}
      else
        case verify_affidavit_envelope(envelope) do
          {:ok, _} -> {:halt, {:ok, envelope}}
          {:error, _} = err -> {:halt, err}
        end
      end
    end)
  end

  defp build_affidavit_envelope(
         buffers,
         ontology_hash,
         row_count,
         lease_epoch,
         lease_nullifier,
         folded_receipt
       ) do
    buffer_count = length(buffers)
    dir_bytes = buffer_count * @affidavit_dir_entry_size

    data_start =
      if buffer_count == 0 do
        @header_size
      else
        band(@header_size + dir_bytes + 63, bnot(63))
      end

    {entries_rev, pages_rev, trailer_offset} =
      Enum.reduce(buffers, {[], [], data_start}, fn buf, {e_acc, p_acc, cursor} ->
        len = byte_size(buf)
        padded_len = band(len + 63, bnot(63))
        pad_len = padded_len - len
        <<page_lo::binary-size(16), _::binary-size(48)>> = :crypto.hash(:sha512, buf)
        entry = <<cursor::unsigned-64-little, len::unsigned-64-little, page_lo::binary-size(16)>>
        padded_page = [buf, :binary.copy(<<0>>, pad_len)]
        {[entry | e_acc], [padded_page | p_acc], cursor + padded_len}
      end)

    header =
      <<@affidavit_magic, 0::unsigned-32-little, row_count::unsigned-64-little,
        buffer_count::unsigned-32-little, 0::unsigned-32-little, ontology_hash::binary-size(32),
        trailer_offset::unsigned-64-little>>

    dir_region =
      if buffer_count == 0 do
        []
      else
        dir_pad = data_start - (@header_size + dir_bytes)
        [Enum.reverse(entries_rev), :binary.copy(<<0>>, dir_pad)]
      end

    payload = IO.iodata_to_binary([header, dir_region, Enum.reverse(pages_rev)])
    payload_digest = sha512_prefix32(payload)

    seal_head =
      sha512_prefix32(
        @affidavit_seal_domain <>
          payload_digest <>
          <<lease_epoch::unsigned-64-little>> <>
          lease_nullifier <>
          folded_receipt
      )

    pqc_seal = <<seal_head::binary-size(32), 0::size(216 * 8)>>

    shadow =
      <<payload_digest::binary-size(32), lease_epoch::unsigned-64-little,
        lease_nullifier::binary-size(32), folded_receipt::binary-size(32),
        pqc_seal::binary-size(248)>>

    <<payload::binary, shadow::binary>>
  end

  defp verify_affidavit_envelope(
         <<@affidavit_magic, flags::unsigned-32-little, row_count::unsigned-64-little,
           buffer_count::unsigned-32-little, reserved::unsigned-32-little,
           ontology_hash::binary-size(32), trailer_offset::unsigned-64-little, _rest::binary>> =
           bin
       ) do
    file_len = byte_size(bin)

    cond do
      file_len < @affidavit_min_size ->
        {:error, :truncated}

      reserved != 0 ->
        {:error, :non_zero_reserved}

      flags != 0 ->
        {:error, {:unsupported_flags, flags}}

      trailer_offset != file_len - @affidavit_shadow_size or trailer_offset < @header_size ->
        {:error, :invalid_trailer_offset}

      true ->
        verify_affidavit_directory_and_shadow(
          bin,
          flags,
          row_count,
          buffer_count,
          ontology_hash,
          trailer_offset
        )
    end
  end

  defp verify_affidavit_directory_and_shadow(
         bin,
         flags,
         row_count,
         buffer_count,
         ontology_hash,
         trailer_offset
       ) do
    dir_bytes = buffer_count * @affidavit_dir_entry_size
    dir_end = @header_size + dir_bytes

    data_start =
      if buffer_count == 0 do
        @header_size
      else
        band(dir_end + 63, bnot(63))
      end

    cond do
      buffer_count == 0 and trailer_offset != @header_size ->
        {:error, :bounds_or_slack}

      data_start > trailer_offset ->
        {:error, :bounds_or_slack}

      buffer_count > 0 and not all_zero_bytes?(binary_part(bin, dir_end, data_start - dir_end)) ->
        {:error, :non_zero_padding}

      true ->
        with {:ok, entries} <-
               verify_and_decode_directory(bin, buffer_count, data_start, trailer_offset),
             <<payload_digest::binary-size(32), lease_epoch::unsigned-64-little,
               lease_nullifier::binary-size(32), folded_receipt::binary-size(32),
               pqc_seal::binary-size(248)>> <-
               binary_part(bin, trailer_offset, @affidavit_shadow_size),
             payload = binary_part(bin, 0, trailer_offset),
             true <- sha512_prefix32(payload) == payload_digest || {:error, :digest_mismatch},
             true <-
               verify_affidavit_seal(
                 payload_digest,
                 lease_epoch,
                 lease_nullifier,
                 folded_receipt,
                 pqc_seal
               ) do
          {:ok,
           %{
             format: :fmam_affidavit,
             flags: flags,
             row_count: row_count,
             buffer_count: buffer_count,
             ontology_hash: ontology_hash,
             trailer_offset: trailer_offset,
             payload_digest: payload_digest,
             lease_epoch: lease_epoch,
             lease_nullifier: lease_nullifier,
             folded_receipt: folded_receipt,
             directory: entries,
             byte_size: byte_size(bin)
           }}
        end
    end
  end

  defp verify_and_decode_directory(_bin, 0, data_start, trailer_offset) do
    if data_start == trailer_offset, do: {:ok, []}, else: {:error, :bounds_or_slack}
  end

  defp verify_and_decode_directory(bin, buffer_count, data_start, trailer_offset) do
    dir_bin = binary_part(bin, @header_size, buffer_count * @affidavit_dir_entry_size)
    verify_dir_entries(dir_bin, bin, data_start, trailer_offset, [])
  end

  defp verify_dir_entries(<<>>, _bin, cursor, trailer_offset, acc) do
    if cursor == trailer_offset do
      {:ok, Enum.reverse(acc)}
    else
      {:error, :bounds_or_slack}
    end
  end

  defp verify_dir_entries(
         <<byte_offset::unsigned-64-little, byte_length::unsigned-64-little,
           page_digest_lo::binary-size(16), rest::binary>>,
         bin,
         cursor,
         trailer_offset,
         acc
       ) do
    end_off = byte_offset + byte_length
    padded_end = band(end_off + 63, bnot(63))

    cond do
      byte_offset != cursor or rem(byte_offset, 64) != 0 ->
        {:error, :bounds_or_slack}

      end_off > trailer_offset or padded_end > trailer_offset ->
        {:error, :bounds_or_slack}

      true ->
        page = binary_part(bin, byte_offset, byte_length)
        <<computed_lo::binary-size(16), _::binary-size(48)>> = :crypto.hash(:sha512, page)

        cond do
          computed_lo != page_digest_lo ->
            {:error, :digest_mismatch}

          not all_zero_bytes?(binary_part(bin, end_off, padded_end - end_off)) ->
            {:error, :non_zero_padding}

          true ->
            entry = %{
              byte_offset: byte_offset,
              byte_length: byte_length,
              page_digest_lo: page_digest_lo
            }

            verify_dir_entries(rest, bin, padded_end, trailer_offset, [entry | acc])
        end
    end
  end

  defp verify_affidavit_seal(
         payload_digest,
         lease_epoch,
         lease_nullifier,
         folded_receipt,
         pqc_seal
       ) do
    seal_head =
      sha512_prefix32(
        @affidavit_seal_domain <>
          payload_digest <>
          <<lease_epoch::unsigned-64-little>> <>
          lease_nullifier <>
          folded_receipt
      )

    expected_seal = <<seal_head::binary-size(32), 0::size(216 * 8)>>

    if pqc_seal == expected_seal do
      true
    else
      {:error, :pqc_seal_failure}
    end
  end

  defp all_zero_bytes?(<<>>), do: true
  defp all_zero_bytes?(<<0, rest::binary>>), do: all_zero_bytes?(rest)
  defp all_zero_bytes?(_), do: false

  defp has_ascii_run_4?(bin), do: scan_ascii_run(bin, 0)

  defp scan_ascii_run(_bin, 4), do: true
  defp scan_ascii_run(<<>>, _run), do: false

  defp scan_ascii_run(<<b, rest::binary>>, run) when b >= 0x20 and b <= 0x7E do
    scan_ascii_run(rest, run + 1)
  end

  defp scan_ascii_run(<<_b, rest::binary>>, _run) do
    scan_ascii_run(rest, 0)
  end

  # Legacy 416B 0x9F1AC401 envelope header/shadow fields are fixed 32 bytes.
  # Computes OTP SHA-512 and returns the leading 32 bytes (NOT ABI v2 64B sha512:).
  defp sha512_prefix32(data) when is_binary(data) do
    <<prefix::binary-size(32), _rest::binary-size(32)>> = :crypto.hash(:sha512, data)
    prefix
  end
end
