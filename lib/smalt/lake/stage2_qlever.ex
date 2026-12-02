defmodule Smalt.Lake.Stage2QLever do
  @moduledoc """
  Stage 2 immutable bulk-indexed semantic lake (QLever-style).

  Responsibilities:
  - Bulk-ingest sealed `.aod` (`AOD0` wire format) and N-Quads/N-Triples shards
    into an immutable `IdTable` with deterministic 64-bit interned term IDs and
    sorted SPO/POS/OSP index tables.
  - Execute bounded `SELECT` and GeoSPARQL (`geof:distance`, `geof:within`)
    slices returning 64-bit interned IDs (and packed 64-bit binary frames for
    Stage 2 -> Stage 1 hydration) with `standing: :candidate, authority: :none`.
  - Structurally refuse any live mutation (`UPDATE`, `INSERT`, `DELETE`, `LOAD`,
    `CLEAR`, `DROP`, `CREATE`, `COPY`, `MOVE`, `ADD`) with
    `{:error, %{standing: "REFUSED", reason: :stage2_write_forbidden}}`.
  """

  alias Smalt.Auth.TenantLaw
  alias Smalt.Raid.SovereignRaid
  alias Smalt.Storage.AOD

  @default_max_limit 10_000
  @default_max_hydration_ids 65_536
  @hyd1_magic 0x4859_4431
  @hyd1_flag_eos 0x0001
  @hyd1_frame_align 64
  @default_graph "<urn:smalt:lake:default>"
  @earth_radius_km 6_371.0088

  @mutation_keywords ~w(INSERT DELETE UPDATE LOAD CLEAR DROP CREATE COPY MOVE ADD)

  defmodule IdTable do
    @moduledoc """
    Immutable bulk-indexed table of 64-bit interned RDF terms and sorted quad indexes.
    """

    @enforce_keys [
      :sealed,
      :index_digest,
      :shard_digests,
      :term_to_id,
      :id_to_term,
      :spo,
      :pos,
      :osp,
      :quad_count
    ]
    defstruct [
      :sealed,
      :index_digest,
      :shard_digests,
      :term_to_id,
      :id_to_term,
      :spo,
      :pos,
      :osp,
      :quad_count,
      geo_points: %{},
      tenant_id: nil
    ]

    @type id64 :: non_neg_integer()
    @type quad_ids :: {id64(), id64(), id64(), id64()}

    @type t :: %__MODULE__{
            sealed: true,
            index_digest: String.t(),
            shard_digests: [String.t()],
            term_to_id: %{String.t() => id64()},
            id_to_term: %{id64() => String.t()},
            spo: [quad_ids()],
            pos: [quad_ids()],
            osp: [quad_ids()],
            quad_count: non_neg_integer(),
            geo_points: %{id64() => {float(), float()}},
            tenant_id: String.t() | nil
          }
  end

  @type shard_input ::
          {:nquads, binary()}
          | {:nquads, binary(), map()}
          | {:nquads_file, Path.t()}
          | {:aod, binary()}
          | {:aod, binary(), map()}
          | {:aod_file, Path.t()}

  @doc """
  Bulk-ingests a list of sealed `.aod` and/or N-Quads shards into an immutable
  `IdTable` with deterministic 64-bit interned IDs and sorted SPO/POS/OSP indexes.

  When `persist_dir: dir` is provided in `opts`, persists the sealed index to disk
  using `Smalt.Storage.AOD` (`index.aod`) and `Smalt.Raid.SovereignRaid` 4-cloud
  erasure-coded shard files (`shard_aws.bin`, `shard_azure.bin`, `shard_gcp.bin`,
  `shard_oci.bin`).
  """
  @spec bulk_ingest([shard_input()], keyword()) :: {:ok, IdTable.t()} | {:error, map()}
  def bulk_ingest(shards, opts \\ []) when is_list(shards) do
    table_tenant = resolve_table_tenant(opts)

    with {:ok, raw_quads, shard_digests} <- ingest_shards(shards, [], [], table_tenant) do
      unique_quads = Enum.uniq(raw_quads)
      {term_to_id, id_to_term, geo_points} = build_dictionary(unique_quads)

      interned_quads =
        Enum.map(unique_quads, fn {s, p, o, g} ->
          {
            Map.fetch!(term_to_id, s),
            Map.fetch!(term_to_id, p),
            Map.fetch!(term_to_id, o),
            Map.fetch!(term_to_id, g)
          }
        end)

      spo = Enum.sort_by(interned_quads, fn {s, p, o, g} -> {s, p, o, g} end)
      pos = Enum.sort_by(interned_quads, fn {s, p, o, g} -> {p, o, s, g} end)
      osp = Enum.sort_by(interned_quads, fn {s, p, o, g} -> {o, s, p, g} end)

      sorted_shard_digests = Enum.sort(shard_digests)
      index_digest = compute_index_digest(spo, sorted_shard_digests)

      table = %IdTable{
        sealed: true,
        index_digest: index_digest,
        shard_digests: sorted_shard_digests,
        term_to_id: term_to_id,
        id_to_term: id_to_term,
        spo: spo,
        pos: pos,
        osp: osp,
        quad_count: length(spo),
        geo_points: geo_points,
        tenant_id: table_tenant
      }

      case Keyword.get(opts, :persist_dir) do
        nil ->
          {:ok, table}

        dir when is_binary(dir) ->
          case persist_to_disk(table, dir) do
            {:ok, _manifest} ->
              {:ok, table}

            {:error, reason} ->
              {:error, %{standing: "REFUSED", reason: {:persist_failed, reason}}}
          end
      end
    end
  end

  @doc """
  Returns the 4 on-disk sovereign cloud shard paths (`:aws`, `:azure`, `:gcp`, `:oci`)
  inside `dir`.
  """
  @spec shard_paths(Path.t()) :: %{SovereignRaid.cloud() => Path.t()}
  def shard_paths(dir) when is_binary(dir) do
    Map.new(SovereignRaid.clouds(), fn cloud ->
      {cloud, Path.join(dir, "shard_#{cloud}.bin")}
    end)
  end

  @doc """
  Persists a sealed `IdTable` to disk using:
  1. `Smalt.Storage.AOD` (`index.aod`) for string-stripped numeric quad index records.
  2. `Smalt.Raid.SovereignRaid` 4-cloud (k=3, m=1) erasure-coded shard files on disk
     (`shard_aws.bin`, `shard_azure.bin`, `shard_gcp.bin`, `shard_oci.bin`) plus
     `raid_manifest.bin`.
  """
  @spec persist_to_disk(IdTable.t(), Path.t()) :: {:ok, map()} | {:error, term()}
  def persist_to_disk(%IdTable{sealed: true} = table, dir) when is_binary(dir) do
    with :ok <- File.mkdir_p(dir),
         aod_path = Path.join(dir, "index.aod"),
         aod_records = spo_to_aod_records(table.spo),
         :ok <- AOD.write_file(aod_path, aod_records),
         payload = :erlang.term_to_binary(table),
         {:ok, stripe} <- SovereignRaid.encode(payload),
         paths = shard_paths(dir),
         :ok <- write_raid_shards(paths, stripe.shards),
         manifest = %{
           k: stripe.k,
           m: stripe.m,
           original_size: stripe.original_size,
           shard_size: stripe.shard_size,
           checksum: stripe.checksum,
           index_digest: table.index_digest,
           quad_count: table.quad_count
         },
         manifest_path = Path.join(dir, "raid_manifest.bin"),
         :ok <- AOD.atomic_write(manifest_path, :erlang.term_to_binary(manifest)) do
      {:ok,
       %{
         dir: dir,
         aod_path: aod_path,
         manifest_path: manifest_path,
         shard_paths: paths,
         checksum: stripe.checksum,
         index_digest: table.index_digest
       }}
    end
  end

  @doc """
  Loads a sealed `IdTable` from disk, verifying `index.aod` via `Smalt.Storage.AOD`
  and reconstructing the full table from the 4-cloud `Smalt.Raid.SovereignRaid`
  shard files (tolerating any 1 deleted shard file on disk losslessly).
  """
  @spec load_from_disk(Path.t()) :: {:ok, IdTable.t()} | {:error, term()}
  def load_from_disk(dir) when is_binary(dir) do
    aod_path = Path.join(dir, "index.aod")
    manifest_path = Path.join(dir, "raid_manifest.bin")
    paths = shard_paths(dir)

    with {:ok, aod} <- AOD.read_file(aod_path),
         {:ok, manifest_bin} <- File.read(manifest_path),
         manifest <- :erlang.binary_to_term(manifest_bin, [:safe]),
         shards = read_available_shards(paths),
         stripe = %{
           k: manifest.k,
           m: manifest.m,
           original_size: manifest.original_size,
           shard_size: manifest.shard_size,
           checksum: manifest.checksum,
           shards: shards
         },
         {:ok, payload} <- SovereignRaid.decode(stripe),
         %IdTable{sealed: true} = table <- :erlang.binary_to_term(payload, [:safe]) do
      if aod.record_count == table.quad_count and table.index_digest == manifest.index_digest do
        {:ok, table}
      else
        {:error, :aod_index_mismatch}
      end
    end
  end

  defp spo_to_aod_records(spo) do
    Enum.map(spo, fn {s, p, o, g} ->
      %{
        "s" => u64_to_i64(s),
        "p" => u64_to_i64(p),
        "o" => u64_to_i64(o),
        "g" => u64_to_i64(g)
      }
    end)
  end

  defp u64_to_i64(n) when is_integer(n) do
    <<signed::signed-64-big>> = <<n::unsigned-64-big>>
    signed
  end

  defp write_raid_shards(paths, shards) do
    Enum.reduce_while(SovereignRaid.clouds(), :ok, fn cloud, :ok ->
      case AOD.atomic_write(Map.fetch!(paths, cloud), Map.fetch!(shards, cloud)) do
        :ok -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, {:shard_write_failed, cloud, reason}}}
      end
    end)
  end

  defp read_available_shards(paths) do
    Enum.reduce(SovereignRaid.clouds(), %{}, fn cloud, acc ->
      case File.read(Map.fetch!(paths, cloud)) do
        {:ok, bin} -> Map.put(acc, cloud, bin)
        {:error, _} -> acc
      end
    end)
  end

  @doc """
  Executes a bounded `SELECT` or GeoSPARQL query against an immutable `IdTable`.

  Returns 64-bit interned IDs in `rows` and a packed 64-bit little-endian binary
  in `packed_ids` for Stage 2 -> Stage 1 hydration. Any live mutation query is
  structurally refused with `{:error, %{standing: "REFUSED", reason: :stage2_write_forbidden}}`.
  """
  @spec query(IdTable.t(), String.t(), keyword()) :: {:ok, map()} | {:error, map()}
  def query(table, sparql, opts \\ [])

  def query(%IdTable{sealed: true} = table, sparql, opts) when is_binary(sparql) do
    max_limit = Keyword.get(opts, :max_limit, @default_max_limit)

    cond do
      mutation_query?(sparql) ->
        {:error, %{standing: "REFUSED", reason: :stage2_write_forbidden}}

      true ->
        with :ok <- check_query_tenant(table, opts),
             {:ok, parsed} <- parse_select(sparql) do
          effective_limit =
            case parsed.limit do
              nil -> max_limit
              n when is_integer(n) and n >= 0 -> min(n, max_limit)
            end

          offset = parsed.offset || 0

          bindings =
            table
            |> evaluate_patterns(parsed.patterns)
            |> apply_filters(parsed.filters, table)

          total_matched = length(bindings)
          sliced = bindings |> Enum.drop(offset) |> Enum.take(effective_limit)
          truncated = total_matched > offset + length(sliced)

          vars =
            case parsed.vars do
              :* ->
                sliced
                |> Enum.flat_map(&Map.keys/1)
                |> Enum.uniq()
                |> Enum.sort()

              list ->
                list
            end

          rows =
            Enum.map(sliced, fn binding ->
              Map.new(vars, fn v -> {v, Map.get(binding, v)} end)
            end)

          packed_ids = pack_rows_u64(rows, vars)

          {:ok,
           %{
             standing: :candidate,
             authority: :none,
             index_digest: table.index_digest,
             vars: vars,
             rows: rows,
             packed_ids: packed_ids,
             row_count: length(rows),
             total_matched: total_matched,
             limit: effective_limit,
             offset: offset,
             truncated: truncated
           }}
        end
    end
  end

  def query(_table, _sparql, _opts) do
    {:error, %{standing: "REFUSED", reason: :invalid_id_table}}
  end

  @doc """
  Structurally refuses any live mutation attempt against Stage 2.
  """
  @spec mutate(IdTable.t(), term()) ::
          {:error, %{standing: String.t(), reason: :stage2_write_forbidden}}
  def mutate(%IdTable{}, _mutation) do
    {:error, %{standing: "REFUSED", reason: :stage2_write_forbidden}}
  end

  @doc """
  Structurally refuses any live SPARQL UPDATE attempt against Stage 2.
  """
  @spec update(IdTable.t(), term()) ::
          {:error, %{standing: String.t(), reason: :stage2_write_forbidden}}
  def update(%IdTable{}, _sparql_update) do
    {:error, %{standing: "REFUSED", reason: :stage2_write_forbidden}}
  end

  @doc "Resolves a 64-bit interned ID back to its canonical RDF term string."
  @spec resolve_id(IdTable.t(), IdTable.id64()) :: {:ok, String.t()} | :error
  def resolve_id(%IdTable{id_to_term: id_to_term}, id) when is_integer(id) do
    Map.fetch(id_to_term, id)
  end

  @doc "Looks up the 64-bit interned ID for a canonical RDF term string."
  @spec intern_id(IdTable.t(), String.t()) :: {:ok, IdTable.id64()} | :error
  def intern_id(%IdTable{term_to_id: term_to_id}, term) when is_binary(term) do
    Map.fetch(term_to_id, term)
  end

  @doc "Computes deterministic 64-bit unsigned ID for a canonical RDF term."
  @spec term_id64(String.t()) :: IdTable.id64()
  def term_id64(term) when is_binary(term) do
    <<id::unsigned-64-big, _rest::binary>> = :crypto.hash(:sha256, term)
    id
  end

  @doc "HYD1 ShmRing hydration frame magic (`0x48594431`)."
  @spec hyd1_magic() :: non_neg_integer()
  def hyd1_magic, do: @hyd1_magic

  @doc "HYD1 end-of-stream flag (`1 <<< 0`)."
  @spec hyd1_flag_eos() :: non_neg_integer()
  def hyd1_flag_eos, do: @hyd1_flag_eos

  @doc "Default maximum hydration working-set IDs (65,536, aligned with arcus)."
  @spec default_max_hydration_ids() :: pos_integer()
  def default_max_hydration_ids, do: @default_max_hydration_ids

  @doc """
  Encodes a packed u64-le binary (or list of 64-bit IDs) into 64-byte-aligned
  `HYD1` ShmRing hydration frames with `HydrationFlagEOS` set on the final frame.
  """
  @spec encode_hyd1_frames(binary() | [IdTable.id64()], keyword()) ::
          {:ok, [binary()]} | {:error, map()}
  def encode_hyd1_frames(packed_or_ids, opts \\ [])

  def encode_hyd1_frames(packed, opts) when is_binary(packed) do
    if rem(byte_size(packed), 8) != 0 do
      {:error, %{standing: "REFUSED", reason: :unaligned_packed_ids}}
    else
      ids = for <<id::unsigned-64-little <- packed>>, do: id
      encode_hyd1_frames(ids, opts)
    end
  end

  def encode_hyd1_frames(ids, opts) when is_list(ids) do
    max_ids = Keyword.get(opts, :max_hydration_ids, @default_max_hydration_ids)
    ids_per_frame = Keyword.get(opts, :ids_per_frame, 7)

    cond do
      length(ids) > max_ids ->
        {:error,
         %{standing: "REFUSED", reason: {:hydration_limit_exceeded, length(ids), max_ids}}}

      ids == [] ->
        {:ok, [build_hyd1_frame([], @hyd1_flag_eos)]}

      true ->
        chunks = Enum.chunk_every(ids, ids_per_frame)
        last_idx = length(chunks) - 1

        frames =
          chunks
          |> Enum.with_index()
          |> Enum.map(fn {chunk, idx} ->
            flags = if idx == last_idx, do: @hyd1_flag_eos, else: 0
            build_hyd1_frame(chunk, flags)
          end)

        {:ok, frames}
    end
  end

  @doc "Decodes a 64-byte-aligned `HYD1` ShmRing hydration frame."
  @spec decode_hyd1_frame(binary()) :: {:ok, map()} | {:error, map()}
  def decode_hyd1_frame(
        <<magic::unsigned-little-32, count::unsigned-little-16, flags::unsigned-little-16,
          rest::binary>> = frame
      ) do
    payload_bytes = count * 8

    cond do
      magic != @hyd1_magic ->
        {:error, %{standing: "REFUSED", reason: {:invalid_hyd1_magic, magic}}}

      rem(byte_size(frame), @hyd1_frame_align) != 0 ->
        {:error, %{standing: "REFUSED", reason: {:unaligned_hyd1_frame, byte_size(frame)}}}

      byte_size(rest) < payload_bytes ->
        {:error, %{standing: "REFUSED", reason: :truncated_hyd1_payload}}

      true ->
        <<payload::binary-size(^payload_bytes), _pad::binary>> = rest
        ids = for <<id::unsigned-64-little <- payload>>, do: id

        {:ok,
         %{
           magic: magic,
           count: count,
           flags: flags,
           eos: Bitwise.band(flags, @hyd1_flag_eos) == @hyd1_flag_eos,
           ids: ids
         }}
    end
  end

  def decode_hyd1_frame(_bin) do
    {:error, %{standing: "REFUSED", reason: :truncated_hyd1_header}}
  end

  defp build_hyd1_frame(ids, flags) do
    payload = for id <- ids, into: <<>>, do: <<id::unsigned-64-little>>

    raw =
      <<@hyd1_magic::unsigned-little-32, length(ids)::unsigned-little-16,
        flags::unsigned-little-16, payload::binary>>

    rem_bytes = rem(byte_size(raw), @hyd1_frame_align)
    pad_bytes = if rem_bytes == 0, do: 0, else: @hyd1_frame_align - rem_bytes
    <<raw::binary, 0::size(pad_bytes * 8)>>
  end

  # ---------------------------------------------------------------------------
  # Shard ingestion (N-Quads & AOD0)
  # ---------------------------------------------------------------------------

  defp ingest_shards([], quads_acc, digests_acc, _table_tenant) do
    {:ok, quads_acc, digests_acc}
  end

  defp ingest_shards([{:nquads, bin} | rest], quads_acc, digests_acc, table_tenant)
       when is_binary(bin) do
    ingest_shards([{:nquads, bin, %{sealed: true}} | rest], quads_acc, digests_acc, table_tenant)
  end

  defp ingest_shards([{:nquads, bin, meta} | rest], quads_acc, digests_acc, table_tenant)
       when is_binary(bin) and is_map(meta) do
    with :ok <- verify_sealed_meta(meta),
         :ok <- verify_shard_tenant(meta, table_tenant),
         {:ok, quads} <- parse_nquads(bin) do
      digest = sha256_hex(bin)
      ingest_shards(rest, quads ++ quads_acc, [digest | digests_acc], table_tenant)
    end
  end

  defp ingest_shards([{:nquads_file, path} | rest], quads_acc, digests_acc, table_tenant)
       when is_binary(path) do
    case File.read(path) do
      {:ok, bin} ->
        ingest_shards(
          [{:nquads, bin, %{sealed: true}} | rest],
          quads_acc,
          digests_acc,
          table_tenant
        )

      {:error, reason} ->
        {:error, %{standing: "REFUSED", reason: {:shard_read_failed, path, reason}}}
    end
  end

  defp ingest_shards([{:aod, bin} | rest], quads_acc, digests_acc, table_tenant)
       when is_binary(bin) do
    ingest_shards([{:aod, bin, %{sealed: true}} | rest], quads_acc, digests_acc, table_tenant)
  end

  defp ingest_shards([{:aod, bin, meta} | rest], quads_acc, digests_acc, table_tenant)
       when is_binary(bin) and is_map(meta) do
    with :ok <- verify_sealed_meta(meta),
         :ok <- verify_shard_tenant(meta, table_tenant),
         {:ok, decoded} <- decode_aod(bin) do
      digest = sha256_hex(bin)
      quads = aod_records_to_quads(decoded.records, digest)
      ingest_shards(rest, quads ++ quads_acc, [digest | digests_acc], table_tenant)
    end
  end

  defp ingest_shards([{:aod_file, path} | rest], quads_acc, digests_acc, table_tenant)
       when is_binary(path) do
    case File.read(path) do
      {:ok, bin} ->
        ingest_shards([{:aod, bin, %{sealed: true}} | rest], quads_acc, digests_acc, table_tenant)

      {:error, reason} ->
        {:error, %{standing: "REFUSED", reason: {:shard_read_failed, path, reason}}}
    end
  end

  defp ingest_shards([other | _], _quads_acc, _digests_acc, _table_tenant) do
    {:error, %{standing: "REFUSED", reason: {:unsupported_shard, other}}}
  end

  defp resolve_table_tenant(opts) do
    cond do
      is_binary(Keyword.get(opts, :tenant_id)) ->
        normalize_tenant(Keyword.get(opts, :tenant_id))

      is_map(Keyword.get(opts, :headers)) ->
        normalize_tenant(TenantLaw.tenant_from_headers(Keyword.get(opts, :headers)))

      true ->
        TenantLaw.home_tenant()
    end
  end

  defp verify_shard_tenant(meta, table_tenant) do
    shard_tenant = Map.get(meta, :tenant_id) || Map.get(meta, "tenant_id")

    cond do
      is_nil(shard_tenant) ->
        :ok

      normalize_tenant(shard_tenant) == normalize_tenant(table_tenant) ->
        :ok

      true ->
        {:error,
         %{
           standing: "REFUSED",
           reason: :tenant_mismatch,
           code: "Forbidden",
           message: TenantLaw.mismatch_message(),
           expected_tenant: table_tenant,
           caller_tenant: shard_tenant
         }}
    end
  end

  defp check_query_tenant(%IdTable{tenant_id: table_tenant}, opts) do
    expected = normalize_tenant(table_tenant || TenantLaw.home_tenant())

    caller =
      cond do
        is_binary(Keyword.get(opts, :tenant_id)) ->
          Keyword.get(opts, :tenant_id)

        is_map(Keyword.get(opts, :headers)) ->
          TenantLaw.tenant_from_headers(Keyword.get(opts, :headers))

        true ->
          nil
      end

    if is_nil(caller) or normalize_tenant(caller) == expected do
      :ok
    else
      {:error,
       %{
         standing: "REFUSED",
         reason: :tenant_mismatch,
         code: "Forbidden",
         message: TenantLaw.mismatch_message(),
         expected_tenant: expected,
         caller_tenant: caller
       }}
    end
  end

  defp normalize_tenant(tid) do
    if tid == TenantLaw.home_tenant() or tid in TenantLaw.legacy_tenants() do
      TenantLaw.home_tenant()
    else
      tid
    end
  end

  defp verify_sealed_meta(%{sealed: false}),
    do: {:error, %{standing: "REFUSED", reason: :unsealed_shard}}

  defp verify_sealed_meta(%{status: :active}),
    do: {:error, %{standing: "REFUSED", reason: :unsealed_shard}}

  defp verify_sealed_meta(_), do: :ok

  # ---------------------------------------------------------------------------
  # N-Quads / N-Triples parser
  # ---------------------------------------------------------------------------

  defp parse_nquads(bin) do
    bin
    |> String.split(~r/\r?\n/)
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {line, line_no}, {:ok, acc} ->
      trimmed = String.trim(line)

      cond do
        trimmed == "" or String.starts_with?(trimmed, "#") ->
          {:cont, {:ok, acc}}

        true ->
          case parse_nquad_line(trimmed) do
            {:ok, quad} ->
              {:cont, {:ok, [quad | acc]}}

            {:error, reason} ->
              {:halt, {:error, %{standing: "REFUSED", reason: {:invalid_nquad, line_no, reason}}}}
          end
      end
    end)
  end

  defp parse_nquad_line(line) do
    if String.ends_with?(line, ".") do
      body = line |> String.slice(0, String.length(line) - 1) |> String.trim()

      case tokenize_rdf_terms(body, []) do
        {:ok, [s, p, o]} ->
          {:ok, {s, p, o, @default_graph}}

        {:ok, [s, p, o, g]} ->
          {:ok, {s, p, o, g}}

        {:ok, _other} ->
          {:error, :unexpected_term_count}

        {:error, reason} ->
          {:error, reason}
      end
    else
      {:error, :missing_trailing_dot}
    end
  end

  defp tokenize_rdf_terms("", acc), do: {:ok, Enum.reverse(acc)}

  defp tokenize_rdf_terms(str, acc) do
    str = String.trim_leading(str)

    cond do
      str == "" ->
        {:ok, Enum.reverse(acc)}

      String.starts_with?(str, "<") ->
        case String.split(str, ">", parts: 2) do
          [iri_body, rest] ->
            tokenize_rdf_terms(rest, [iri_body <> ">" | acc])

          _ ->
            {:error, :unterminated_iri}
        end

      String.starts_with?(str, "\"") ->
        case consume_literal(str) do
          {:ok, lit, rest} -> tokenize_rdf_terms(rest, [lit | acc])
          {:error, reason} -> {:error, reason}
        end

      String.starts_with?(str, "_:") ->
        case Regex.run(~r/^(_:[^\s]+)(.*)$/s, str) do
          [_, bnode, rest] -> tokenize_rdf_terms(rest, [bnode | acc])
          _ -> {:error, :invalid_bnode}
        end

      true ->
        {:error, :unexpected_token}
    end
  end

  defp consume_literal(<<"\"", rest::binary>>) do
    case scan_quoted(rest, ["\""]) do
      {:ok, quoted, after_quote} ->
        cond do
          String.starts_with?(after_quote, "^^<") ->
            case String.split(after_quote, ">", parts: 2) do
              [dt_prefix, tail] -> {:ok, quoted <> dt_prefix <> ">", tail}
              _ -> {:error, :unterminated_datatype}
            end

          String.starts_with?(after_quote, "@") ->
            case Regex.run(~r/^(@[A-Za-z0-9-]+)(.*)$/s, after_quote) do
              [_, lang, tail] -> {:ok, quoted <> lang, tail}
              _ -> {:error, :invalid_lang_tag}
            end

          true ->
            {:ok, quoted, after_quote}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp scan_quoted("", _acc), do: {:error, :unterminated_literal}

  defp scan_quoted(<<"\\", ch::utf8, rest::binary>>, acc) do
    scan_quoted(rest, [<<ch::utf8>>, "\\" | acc])
  end

  defp scan_quoted(<<"\"", rest::binary>>, acc) do
    {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary() |> Kernel.<>("\""), rest}
  end

  defp scan_quoted(<<ch::utf8, rest::binary>>, acc) do
    scan_quoted(rest, [<<ch::utf8>> | acc])
  end

  # ---------------------------------------------------------------------------
  # AOD0 binary decoder (delegates to Smalt.Storage.AOD)
  # ---------------------------------------------------------------------------

  defp decode_aod(bin) when is_binary(bin) do
    case AOD.decode(bin) do
      {:ok, decoded} ->
        {:ok, decoded}

      {:error, :invalid_magic} ->
        {:error, %{standing: "REFUSED", reason: :invalid_aod_magic}}

      {:error, :truncated} ->
        {:error, %{standing: "REFUSED", reason: :truncated_aod}}

      {:error, reason} ->
        {:error, %{standing: "REFUSED", reason: {:corrupt_aod, reason}}}
    end
  end

  defp aod_records_to_quads(records, shard_digest) do
    graph = "<urn:smalt:aod:#{shard_digest}>"

    records
    |> Enum.with_index()
    |> Enum.flat_map(fn {rec, idx} ->
      subject = "<urn:smalt:aod:#{shard_digest}:rec:#{idx}>"
      fields = if is_struct(rec), do: Map.from_struct(rec), else: rec

      Enum.map(fields, fn {k, v} ->
        predicate = "<urn:smalt:aod:field:#{k}>"
        object = scalar_to_rdf_literal(v)
        {subject, predicate, object, graph}
      end)
    end)
  end

  defp scalar_to_rdf_literal(nil), do: "\"nil\"^^<urn:smalt:type:nil>"

  defp scalar_to_rdf_literal(b) when is_boolean(b),
    do: "\"#{b}\"^^<http://www.w3.org/2001/XMLSchema#boolean>"

  defp scalar_to_rdf_literal(n) when is_integer(n),
    do: "\"#{n}\"^^<http://www.w3.org/2001/XMLSchema#integer>"

  defp scalar_to_rdf_literal(f) when is_float(f),
    do: "\"#{Float.to_string(f)}\"^^<http://www.w3.org/2001/XMLSchema#double>"

  # ---------------------------------------------------------------------------
  # Dictionary & index construction
  # ---------------------------------------------------------------------------

  defp build_dictionary(quads) do
    terms =
      quads
      |> Enum.flat_map(fn {s, p, o, g} -> [s, p, o, g] end)
      |> Enum.uniq()
      |> Enum.sort()

    Enum.reduce(terms, {%{}, %{}, %{}}, fn term, {t2i, i2t, geo} ->
      id = allocate_id64(term, i2t)
      geo = maybe_index_geo(geo, id, term)
      {Map.put(t2i, term, id), Map.put(i2t, id, term), geo}
    end)
  end

  defp allocate_id64(term, id_to_term) do
    base = term_id64(term)
    resolve_collision(base, term, id_to_term)
  end

  defp resolve_collision(id, term, id_to_term) do
    case Map.get(id_to_term, id) do
      nil -> id
      ^term -> id
      _other -> resolve_collision(rem(id + 1, 18_446_744_073_709_551_616), term, id_to_term)
    end
  end

  defp maybe_index_geo(geo, id, term) do
    case parse_wkt_point(term) do
      {:ok, {lon, lat}} -> Map.put(geo, id, {lon, lat})
      :error -> geo
    end
  end

  defp parse_wkt_point(term) when is_binary(term) do
    case Regex.run(
           ~r/POINT\s*\(\s*([-+]?\d+(?:\.\d+)?)\s+([-+]?\d+(?:\.\d+)?)\s*\)/i,
           term
         ) do
      [_, lon_s, lat_s] ->
        with {lon, ""} <- Float.parse(lon_s),
             {lat, ""} <- Float.parse(lat_s) do
          {:ok, {lon, lat}}
        else
          _ -> :error
        end

      _ ->
        :error
    end
  end

  defp compute_index_digest(spo, sorted_shard_digests) do
    hash_state = :crypto.hash_init(:sha256)

    hash_state =
      Enum.reduce(sorted_shard_digests, hash_state, fn d, acc ->
        :crypto.hash_update(acc, d)
      end)

    hash_state =
      Enum.reduce(spo, hash_state, fn {s, p, o, g}, acc ->
        :crypto.hash_update(
          acc,
          <<s::unsigned-64-big, p::unsigned-64-big, o::unsigned-64-big, g::unsigned-64-big>>
        )
      end)

    hash_state |> :crypto.hash_final() |> Base.encode16(case: :lower)
  end

  # ---------------------------------------------------------------------------
  # Structural write refusal
  # ---------------------------------------------------------------------------

  defp mutation_query?(sparql) do
    stripped = strip_strings_and_iris(sparql)

    Enum.any?(@mutation_keywords, fn kw ->
      Regex.match?(~r/(?:^|[^A-Za-z0-9_])#{kw}(?:$|[^A-Za-z0-9_])/i, stripped)
    end)
  end

  defp strip_strings_and_iris(sparql) do
    sparql
    |> String.replace(~r/"(?:\\.|[^"\\])*"/, " ")
    |> String.replace(~r/'(?:\\.|[^'\\])*'/, " ")
    |> String.replace(~r/<[^>]*>/, " ")
    |> String.replace(~r/#[^\n]*/, " ")
  end

  # ---------------------------------------------------------------------------
  # SELECT / GeoSPARQL parser & evaluator
  # ---------------------------------------------------------------------------

  defp parse_select(sparql) do
    cleaned = Regex.replace(~r/(^|\s)#[^\n]*/, sparql, "\\1")

    case Regex.run(
           ~r/SELECT\s+(.*?)\s+WHERE\s*\{(.*)\}(.*)$/is,
           String.trim(cleaned)
         ) do
      [_, proj_str, where_body, tail] ->
        vars = parse_projection(String.trim(proj_str))
        limit = parse_modifier(tail, "LIMIT")
        offset = parse_modifier(tail, "OFFSET")

        with {:ok, patterns, filters} <- parse_where_body(where_body) do
          {:ok, %{vars: vars, patterns: patterns, filters: filters, limit: limit, offset: offset}}
        end

      _ ->
        {:error, %{standing: "REFUSED", reason: :invalid_select_query}}
    end
  end

  defp parse_projection("*"), do: :*

  defp parse_projection(proj_str) do
    Regex.scan(~r/\?([A-Za-z_][A-Za-z0-9_]*)/, proj_str)
    |> Enum.map(fn [_, name] -> name end)
    |> Enum.uniq()
  end

  defp parse_modifier(tail, keyword) do
    case Regex.run(~r/#{keyword}\s+(\d+)/i, tail) do
      [_, num_str] -> String.to_integer(num_str)
      _ -> nil
    end
  end

  defp parse_where_body(body) do
    {filters, remaining} = extract_filters(body)

    statements =
      remaining
      |> String.split(~r/\s*\.\s*(?=\S|$)/)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    Enum.reduce_while(statements, {:ok, []}, fn stmt, {:ok, acc} ->
      case parse_triple_pattern(stmt) do
        {:ok, pat} -> {:cont, {:ok, [pat | acc]}}
        {:error, reason} -> {:halt, {:error, %{standing: "REFUSED", reason: reason}}}
      end
    end)
    |> case do
      {:ok, patterns} -> {:ok, Enum.reverse(patterns), filters}
      err -> err
    end
  end

  defp extract_filters(body) do
    distance_regex =
      ~r/FILTER\s*\(\s*geof:distance\s*\(\s*\?([A-Za-z_][A-Za-z0-9_]*)\s*,\s*"([^"]+)"(?:\^\^<[^>]+>)?\s*\)\s*(<=|<)\s*([-+]?\d+(?:\.\d+)?)\s*\)/i

    within_regex =
      ~r/FILTER\s*\(\s*geof:within\s*\(\s*\?([A-Za-z_][A-Za-z0-9_]*)\s*,\s*([-+]?\d+(?:\.\d+)?)\s*,\s*([-+]?\d+(?:\.\d+)?)\s*,\s*([-+]?\d+(?:\.\d+)?)\s*,\s*([-+]?\d+(?:\.\d+)?)\s*\)\s*\)/i

    distance_filters =
      Regex.scan(distance_regex, body)
      |> Enum.map(fn [_, var, wkt, op, dist_s] ->
        {:ok, {lon, lat}} = parse_wkt_point(wkt)
        {dist, _} = Float.parse(dist_s)
        {:geo_distance, var, {lon, lat}, op, dist}
      end)

    within_filters =
      Regex.scan(within_regex, body)
      |> Enum.map(fn [_, var, min_lon_s, min_lat_s, max_lon_s, max_lat_s] ->
        {min_lon, _} = Float.parse(min_lon_s)
        {min_lat, _} = Float.parse(min_lat_s)
        {max_lon, _} = Float.parse(max_lon_s)
        {max_lat, _} = Float.parse(max_lat_s)
        {:geo_within, var, {min_lon, min_lat, max_lon, max_lat}}
      end)

    remaining =
      body
      |> then(&Regex.replace(distance_regex, &1, ""))
      |> then(&Regex.replace(within_regex, &1, ""))

    {distance_filters ++ within_filters, remaining}
  end

  defp parse_triple_pattern(stmt) do
    case tokenize_pattern_terms(stmt, []) do
      {:ok, [s, p, o]} -> {:ok, {s, p, o}}
      {:ok, _} -> {:error, :invalid_triple_pattern}
      {:error, reason} -> {:error, reason}
    end
  end

  defp tokenize_pattern_terms("", acc), do: {:ok, Enum.reverse(acc)}

  defp tokenize_pattern_terms(str, acc) do
    str = String.trim_leading(str)

    cond do
      str == "" ->
        {:ok, Enum.reverse(acc)}

      String.starts_with?(str, "?") ->
        case Regex.run(~r/^\?([A-Za-z_][A-Za-z0-9_]*)(.*)$/s, str) do
          [_, var, rest] -> tokenize_pattern_terms(rest, [{:var, var} | acc])
          _ -> {:error, :invalid_variable}
        end

      String.starts_with?(str, "<") ->
        case String.split(str, ">", parts: 2) do
          [iri_body, rest] -> tokenize_pattern_terms(rest, [{:term, iri_body <> ">"} | acc])
          _ -> {:error, :unterminated_iri}
        end

      String.starts_with?(str, "\"") ->
        case consume_literal(str) do
          {:ok, lit, rest} -> tokenize_pattern_terms(rest, [{:term, lit} | acc])
          {:error, reason} -> {:error, reason}
        end

      true ->
        {:error, :unexpected_pattern_token}
    end
  end

  defp evaluate_patterns(table, patterns) do
    Enum.reduce(patterns, [%{}], fn pattern, bindings ->
      Enum.flat_map(bindings, fn binding ->
        match_pattern(table, pattern, binding)
      end)
    end)
  end

  defp match_pattern(table, {s_pat, p_pat, o_pat}, binding) do
    s_bound = resolve_pattern_term(s_pat, binding, table.term_to_id)
    p_bound = resolve_pattern_term(p_pat, binding, table.term_to_id)
    o_bound = resolve_pattern_term(o_pat, binding, table.term_to_id)

    if s_bound == :not_found or p_bound == :not_found or o_bound == :not_found do
      []
    else
      index = select_index(table, s_bound, p_bound, o_bound)

      Enum.reduce(index, [], fn {s_id, p_id, o_id, _g_id}, acc ->
        with {:ok, b1} <- unify(s_pat, s_bound, s_id, binding),
             {:ok, b2} <- unify(p_pat, p_bound, p_id, b1),
             {:ok, b3} <- unify(o_pat, o_bound, o_id, b2) do
          [b3 | acc]
        else
          :nomatch -> acc
        end
      end)
      |> Enum.reverse()
    end
  end

  defp resolve_pattern_term({:var, name}, binding, _t2i) do
    case Map.fetch(binding, name) do
      {:ok, id} -> {:bound, id}
      :error -> :unbound
    end
  end

  defp resolve_pattern_term({:term, term}, _binding, t2i) do
    case Map.fetch(t2i, term) do
      {:ok, id} -> {:bound, id}
      :error -> :not_found
    end
  end

  defp select_index(table, {:bound, _}, _, _), do: table.spo
  defp select_index(table, :unbound, {:bound, _}, _), do: table.pos
  defp select_index(table, :unbound, :unbound, {:bound, _}), do: table.osp
  defp select_index(table, :unbound, :unbound, :unbound), do: table.spo

  defp unify(_pat, {:bound, expected}, actual, binding) when expected == actual,
    do: {:ok, binding}

  defp unify(_pat, {:bound, _expected}, _actual, _binding), do: :nomatch

  defp unify({:var, name}, :unbound, actual, binding),
    do: {:ok, Map.put(binding, name, actual)}

  defp apply_filters(bindings, [], _table), do: bindings

  defp apply_filters(bindings, filters, table) do
    Enum.filter(bindings, fn binding ->
      Enum.all?(filters, &eval_filter(&1, binding, table))
    end)
  end

  defp eval_filter({:geo_distance, var, {lon2, lat2}, op, max_km}, binding, table) do
    with {:ok, id} <- Map.fetch(binding, var),
         {:ok, {lon1, lat1}} <- Map.fetch(table.geo_points, id) do
      dist = haversine_km(lat1, lon1, lat2, lon2)

      case op do
        "<=" -> dist <= max_km
        "<" -> dist < max_km
      end
    else
      _ -> false
    end
  end

  defp eval_filter({:geo_within, var, {min_lon, min_lat, max_lon, max_lat}}, binding, table) do
    with {:ok, id} <- Map.fetch(binding, var),
         {:ok, {lon, lat}} <- Map.fetch(table.geo_points, id) do
      lon >= min_lon and lon <= max_lon and lat >= min_lat and lat <= max_lat
    else
      _ -> false
    end
  end

  defp haversine_km(lat1, lon1, lat2, lon2) do
    rad = :math.pi() / 180.0
    dlat = (lat2 - lat1) * rad
    dlon = (lon2 - lon1) * rad

    a =
      :math.sin(dlat / 2) * :math.sin(dlat / 2) +
        :math.cos(lat1 * rad) * :math.cos(lat2 * rad) *
          :math.sin(dlon / 2) * :math.sin(dlon / 2)

    c = 2 * :math.atan2(:math.sqrt(a), :math.sqrt(1 - a))
    @earth_radius_km * c
  end

  defp pack_rows_u64(rows, vars) do
    for row <- rows, var <- vars, into: <<>> do
      id = Map.get(row, var, 0)
      <<id::unsigned-64-little>>
    end
  end

  defp sha256_hex(bin) do
    :crypto.hash(:sha256, bin) |> Base.encode16(case: :lower)
  end
end
