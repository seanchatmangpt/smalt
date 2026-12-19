defmodule Smalt.Sync.Frame do
  # BK-39 unblock fix (compile-freeze SLA, disclosed in both lanes' receipts):
  # bxor/2 needs Bitwise; the owner lane was mid-write and the shared compile
  # was frozen for all lanes.
  import Bitwise

  @moduledoc """
  ATH-1 wire frame codec (domain-blind binary sync ingress). Byte-identical
  to the landed ATH-2 client codec (`workspace/lib/engine/codec.ts`).

  Frame layout (all integers big-endian, fixed 41-byte header):

      offset size field
      0      4    magic   = 0x534D4C54 ("SMLT")
      4      4    len     = payload byte length
      8      8    client_id (u64, producer identity as integer)
      16     8    seq       (u64, strictly monotonic per client)
      24     8    ts_ms     (u64, producer epoch millis)
      32     4    crc32     (IEEE CRC-32 over PAYLOAD only; vector 0xCBF43926)
      36     1    op        (integer opcode, checked never interpreted)
      37     4    reserved  (zero pad)
      41     len  payload

  Typed decode failures — every violation is a value, never a raise; the
  codes match the client codec's `CodecError` discriminants:

      {:error, {:bad_frame, "SHORT_FRAME"}}   # < 41 bytes for a header
      {:error, {:bad_frame, "BAD_MAGIC"}}     # MAGIC mismatch
      {:error, {:bad_frame, "BAD_LEN"}}       # declared LEN not fully present
      {:error, {:bad_frame, "BAD_RESERVED"}}  # reserved pad (offset 37..40) not zero

  A boundary-well-formed frame whose payload CRC fails is still returned as
  `{:ok, frame, rest}` with `frame.crc_ok == false` — the receiver turns
  that into the per-frame "BAD_CRC32" refusal; the batch continues.

  No domain word appears in this module: frames move opaque bytes; the `op`
  byte is checked as an integer, never interpreted.
  """

  @magic 0x534D4C54
  @header_bytes 41

  @doc "Wire magic (0x534D4C54)."
  def magic, do: @magic

  @doc "Fixed header size in bytes (41, including the 4-byte reserved pad)."
  def header_bytes, do: @header_bytes

  @doc """
  Encodes one frame. `frame` is a map with `:client_id`, `:seq`, `:ts_ms`
  (non-negative integers), optional `:op` (0..255, default 0) and
  `:payload` (binary). CRC32 is computed over the payload.
  """
  @spec encode(%{
          required(:client_id) => non_neg_integer(),
          required(:seq) => non_neg_integer(),
          required(:ts_ms) => non_neg_integer(),
          optional(:op) => non_neg_integer(),
          required(:payload) => binary()
        }) :: binary()
  def encode(%{client_id: c, seq: s, ts_ms: ts, payload: p} = f)
      when is_integer(c) and c >= 0 and is_integer(s) and s >= 0 and
             is_integer(ts) and ts >= 0 and is_binary(p) do
    op = Map.get(f, :op, 0)

    op in 0..255 ||
      raise ArgumentError,
            "Smalt.Sync.Frame.encode/1: :op must be an integer in 0..255, got: #{inspect(op)}"

    crc = :erlang.crc32(p)
    <<@magic::32, byte_size(p)::32, c::64, s::64, ts::64, crc::32, op::8, 0::32, p::binary>>
  end

  @doc """
  Decodes the first frame in `bin`. Returns `{:ok, frame, rest}` where
  `frame` carries `:client_id, :seq, :ts_ms, :op, :payload, :crc32,
  :crc_ok, :wire` (the exact bytes this frame occupied — the store feeds
  `:wire` to the receipt chain), or a typed
  `{:error, {:bad_frame, code}}` with code a `CodecError`-matching string.
  """
  @spec decode(binary()) ::
          {:ok, map(), binary()} | {:error, {:bad_frame, String.t()}}
  def decode(bin) when is_binary(bin) and byte_size(bin) < @header_bytes do
    {:error, {:bad_frame, "SHORT_FRAME"}}
  end

  def decode(bin) when is_binary(bin) do
    case bin do
      <<@magic::32, len::32, c::64, s::64, ts::64, crc::32, op::8, pad::binary-size(4),
        rest::binary>> ->
        if pad != <<0::32>> do
          # Reserved-zero law (doc/guard gap, EXPL8-R typed residue): the
          # header's reserved bytes pad the enumerated fields to the pinned
          # 41-byte wire header and are zero on the wire (ath1 court pins
          # pad == 0 on the encode side); a nonzero pad is a malformed
          # frame, refused typed, never silently accepted.
          {:error, {:bad_frame, "BAD_RESERVED"}}
        else
          case rest do
          <<payload::binary-size(^len), remainder::binary>> ->
            {:ok,
             %{
               client_id: c,
               seq: s,
               ts_ms: ts,
               op: op,
               payload: payload,
               crc32: crc,
               crc_ok: len == 0 or :erlang.crc32(payload) == crc,
               wire: binary_part(bin, 0, @header_bytes + len)
             }, remainder}

          _ ->
            {:error, {:bad_frame, "BAD_LEN"}}
          end
        end

      _ ->
        {:error, {:bad_frame, "BAD_MAGIC"}}
    end
  end

  @doc """
  Court fixture helper: flips the first payload byte so the stored CRC no
  longer matches. Requires a non-empty payload.
  """
  def corrupt_payload(frame_bin) do
    <<@magic::32, len::32, c::64, s::64, ts::64, crc::32, op::8, pad::32, first::8,
      rest::binary>> = frame_bin

    <<@magic::32, len::32, c::64, s::64, ts::64, crc::32, op::8, pad::32, bxor(first, 0xFF)::8,
      rest::binary>>
  end
end

defmodule Smalt.Sync.Batch do
  @moduledoc """
  ATH-1 batch decode: a batch body is a concatenation of `Smalt.Sync.Frame`
  frames. Integrity first — decode + integrity classification completes
  before any commit.

  Batch-fatal (corrupt-header class: `EMPTY`, `SHORT_FRAME`, `BAD_MAGIC`,
  `BAD_LEN` on any frame boundary) → the connection-level refusal face;
  nothing is committed. `BAD_CRC32` and `SEQ_REGRESSION` are per-frame
  refusals (prior admits stand; the per-client seq baseline never advances
  past a refused frame, so a later frame with seq > baseline can still
  admit).
  """

  alias Smalt.Sync.Frame

  @doc """
  Decodes a batch body into frames, enforcing per-client strict seq
  monotonicity. `last_seq` is the per-client baseline the caller reads from
  the committed store (0 when none).

  Returns `{:ok, frames}` — every frame carries either `:refusal` (typed
  code string) or no refusal (candidate for governance) — or a batch-fatal
  `{:error, {:bad_batch, code}}` (client `CodecError`-matching codes).
  """
  @spec decode(binary(), non_neg_integer()) ::
          {:ok, [map()]} | {:error, {:bad_batch, String.t()}}
  def decode(bin, last_seq) when is_binary(bin) and is_integer(last_seq) do
    if byte_size(bin) == 0 do
      {:error, {:bad_batch, "EMPTY"}}
    else
      decode_frames(bin, last_seq, [])
    end
  end

  defp decode_frames(<<>>, _last_seq, acc), do: {:ok, Enum.reverse(acc)}

  defp decode_frames(bin, last_seq, acc) do
    case Frame.decode(bin) do
      {:ok, frame, rest} ->
        cond do
          not frame.crc_ok ->
            decode_frames(rest, last_seq, [Map.put(frame, :refusal, "BAD_CRC32") | acc])

          frame.seq <= last_seq ->
            decode_frames(rest, last_seq, [Map.put(frame, :refusal, "SEQ_REGRESSION") | acc])

          true ->
            decode_frames(rest, max(last_seq, frame.seq), [frame | acc])
        end

      {:error, {:bad_frame, code}} ->
        {:error, {:bad_batch, code}}
    end
  end
end

defmodule Smalt.Sync.Guard do
  @moduledoc """
  ATH-1 per-frame governance dispatch. The verdict contract is the
  operator's byte contract:

      {:admit, <<0::8>>}                        — admit
      {:andon, <<1::8, ReasonLen::16, Reason::binary>>} — immediate ANDON,
      commit never fires for the frame

  Seam (identical shape to `Smalt.Powl2.Executor.run_guard/4`'s nil arm):
  `run_guard/2` with a `nil` guard admits — the stub/unset face. When
  `:smalt, :sync_guard` is `:wasm`, the frame payload is dispatched through
  the EXISTING `Smalt.Wasm.Bridge` path (`eval/2`, pool + packet-4 port;
  with `:wasm_binary_path` unset the stub runner face applies, same as
  everywhere else in the repo — no new sandbox seam is invented).

  A configured refuse-op (`:smalt, :sync_guard => {:fun, fun}`) lets a
  court inject a REAL law function (never a mock) that returns the verdict
  bytes above.
  """

  alias Smalt.Wasm.Bridge

  @doc "Decodes a verdict map from `Bridge.eval/2` into the byte contract."
  def verdict_bytes({:ok, %{"conforms" => true}}), do: {:admit, <<0::8>>}

  def verdict_bytes({:ok, %{"conforms" => false} = verdict}) do
    reason = verdict["reason"] || "law-refused"
    {:andon, <<1::8, byte_size(reason)::16, reason::binary>>}
  end

  def verdict_bytes({:ok, %{"ok" => false, "error" => %{"message" => msg}}}) do
    {:andon, <<1::8, byte_size(msg)::16, msg::binary>>}
  end

  def verdict_bytes({:ok, %{"result" => %{"error" => msg}}}) when is_binary(msg) do
    {:andon, <<1::8, byte_size(msg)::16, msg::binary>>}
  end

  def verdict_bytes({:error, {:abi_refusal, %{message: msg}}}) do
    {:andon, <<1::8, byte_size(msg)::16, msg::binary>>}
  end

  def verdict_bytes(other) do
    msg = "guard-unresolved: " <> inspect(other)
    {:andon, <<1::8, byte_size(msg)::16, msg::binary>>}
  end

  @doc """
  Runs the configured guard for one frame payload.

      nil               -> {:admit, <<0>>}          (unset seam, admit face)
      {:fun, fun}       -> fun.(payload) verdict bytes enforced
      :wasm             -> Smalt.Wasm.Bridge.eval/2, verdict mapped to bytes
  """
  def run_guard(payload, guard) when is_binary(payload) do
    case guard || Application.get_env(:smalt, :sync_guard) do
      nil ->
        {:admit, <<0::8>>}

      {:fun, fun} when is_function(fun, 1) ->
        normalize(fun.(payload))

      :wasm ->
        request = Bridge.pack_focus_node(%{"text" => Base.encode64(payload)})
        Bridge.eval(request) |> verdict_bytes()
    end
  end

  defp normalize({:admit, _} = ok), do: ok

  defp normalize({:andon, <<1::8, len::16, reason::binary>>}) when byte_size(reason) == len,
    do: {:andon, <<1::8, len::16, reason::binary>>}

  defp normalize(other) do
    msg = "guard-invalid-verdict: " <> inspect(other)
    {:andon, <<1::8, byte_size(msg)::16, msg::binary>>}
  end

  @doc "Reason bytes out of an ANDON verdict."
  def reason({:andon, <<1::8, _len::16, reason::binary>>}), do: reason
end

defmodule Smalt.Sync.Receipt do
  @moduledoc """
  ATH-1 receipt: the server mirror of the landed client minter
  (`workspace/lib/engine/receipt.ts` `mintReceiptToken` + `merkle.ts`
  `Accumulator`, kind "sha256-chain").

  Chain law (identical algebra both sides): first leaf
  `h = sha256(sha256(frame_bytes))`; every later leaf
  `h = sha256(prev_root <> sha256(frame_bytes))`.

  Receipt layout (320 bytes = 40 x 8-byte words, big-endian):

      bytes  0..3   magic 0x534D4C54 ("SMLT")
      bytes  4..7   version 1
      bytes  8..15  leafCount uint64 BE (frames sealed)
      bytes 16..47  sha256-chain root (32 bytes)
      bytes 48..319 reserved, all zero

  The token is lowercase hex (640 chars). `Smalt.Egress.SyncRoutes` returns
  it as `receiptToken`; the client's `verifyReceipt` recomputes the chain
  over the synced frames and compares.
  """

  @receipt_bytes 320
  @version 1
  @magic 0x534D4C54

  @type chain :: %{root: binary() | nil, count: non_neg_integer()}

  @doc "Receipt size in bytes (320 = 40 words of 8 bytes)."
  def size_bytes, do: @receipt_bytes

  @doc "The empty running chain (no leaves folded)."
  def empty_chain, do: %{root: nil, count: 0}

  @doc "Folds one frame's wire bytes into the running chain."
  @spec absorb(chain(), binary()) :: chain()
  def absorb(%{root: nil}, frame_bytes) do
    leaf = :crypto.hash(:sha256, frame_bytes)
    %{root: :crypto.hash(:sha256, leaf), count: 1}
  end

  def absorb(%{root: root, count: n}, frame_bytes) do
    leaf = :crypto.hash(:sha256, frame_bytes)
    %{root: :crypto.hash(:sha256, root <> leaf), count: n + 1}
  end

  @doc """
  Mints the 320-byte receipt from the chain state and seals it as lowercase
  hex — byte-identical to `mintReceiptToken(leafCount, rootHex)` client-side.
  """
  @spec mint(chain()) :: String.t()
  def mint(%{root: root, count: count}) do
    root_hex = root && Base.encode16(root, case: :lower)

    <<@magic::32, @version::32, count::64,
      root_bytes(root_hex)::binary-size(32), 0::(272 * 8)>>
    |> Base.encode16(case: :lower)
  end

  defp root_bytes(nil), do: <<0::256>>
  defp root_bytes(hex), do: Base.decode16!(hex, case: :lower)
end

defmodule Smalt.Sync.Store do
  @moduledoc """
  ATH-1 committed-frame table: a namespaced GENERIC ETS table
  (`:smalt_sync_frames`, `:ordered_set`, keys are opaque 16-byte binaries
  `<<client_id::64, seq::64>>`) with the same CAS law as `Smalt.Store`:
  the last-seq check AND the insert run as ONE serialized `handle_call` in
  this GenServer, so two racing batches cannot both admit the same seq.

  Per-client meta row (8-byte key `<<client_id::64>>`) carries
  `{:sync_meta, last_seq, chain}` — the seq baseline plus the running
  sha256-chain state (`Smalt.Sync.Receipt.chain()`).

  Journaling: when `:smalt, :journal_sink_dir` is configured, every commit
  appends via the existing `Smalt.Storage.JournalSink` under the sync
  event code `0x0A03` (disjoint from Store's 0x0A01/0x0A02 and the
  OcelEmitter codes; replay filters by event type). Fail-safe log-drop law
  identical to `Smalt.Store.journal_mutation/3`: a sink failure never
  crashes the data plane.

  Documented deviation: `Smalt.Store` only admits tables from the
  ggen-projected `Smalt.StoreTables` registry (hand-editing the generated
  registry is banned), so the sync table is namespaced under the sync
  subsystem with Store-identical CAS/journal semantics rather than living
  inside the Store GenServer itself.
  """

  use GenServer

  require Logger

  @table :smalt_sync_frames
  @journal_evt_sync 0x0A03

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Singleton lookup: a child of `Smalt.Plane.DataSupervisor`. A plain whereis;
  when absent it restarts the child under the supervisor (compatibility) and
  raises if the data plane is not booted. Never starts an unlinked process.
  """
  def ensure do
    case GenServer.whereis(__MODULE__) do
      nil -> Smalt.Plane.DataSupervisor.ensure_child(__MODULE__)
      _pid -> :ok
    end
  end

  @doc "The ETS table name."
  def table, do: @table

  @doc "Row count — the courts' zero-mutation assertion face."
  def row_count do
    ensure()

    case :ets.info(@table) do
      :undefined -> 0
      info -> Keyword.get(info, :size, 0)
    end
  end

  @doc """
  Serialized CAS commit for one admitted frame: refuses `seq <= last_seq`
  for the client (typed `{:error, :seq_regression}`), else inserts
  `<<client_id::64, seq::64>> -> wire_bytes` and advances the meta row
  (last_seq + running sha256-chain). Returns
  `{:ok, %{seq:, last_seq:, chain:}}`.

  E8-T7 guard tightening: `client_id`/`seq` must be non-negative integers
  and `frame_wire` a binary — a negative seq would build `<<seq::64>>`
  ArgumentError-side (crashing the CAS GenServer) and a non-binary wire
  would raise inside `:crypto.hash`; both refuse typed instead.
  """
  def commit(client_id, seq, frame_wire)
      when is_integer(client_id) and client_id >= 0 and is_integer(seq) and seq >= 0 and
             is_binary(frame_wire) do
    ensure()
    GenServer.call(__MODULE__, {:commit, client_id, seq, frame_wire}, 5_000)
  end

  @doc """
  Per-client head: `{:ok, last_seq, chain}` — `last_seq` 0 and
  `Smalt.Sync.Receipt.empty_chain()` when the client has no commits.
  """
  def baseline(client_id) do
    ensure()

    case :ets.lookup(@table, <<client_id::64>>) do
      [{_, {:sync_meta, last_seq, chain}}] -> {:ok, last_seq, chain}
      [] -> {:ok, 0, Smalt.Sync.Receipt.empty_chain()}
    end
  end

  # -- GenServer -------------------------------------------------------------

  @impl true
  def init(_opts) do
    if :ets.info(@table) == :undefined do
      # SPOF-B / A-4: heir 3-tuple (shadow-table law, EhThrottle idiom) — a
      # crash/exit of the owner (or its unlinked starter's process class) no
      # longer silently wipes the sync frame table; it transfers to :init and
      # the next ensure/0 re-adopts it with the data intact.
      heir = Process.whereis(:init) || self()

      :ets.new(@table, [
        :ordered_set,
        :public,
        :named_table,
        read_concurrency: true,
        write_concurrency: true,
        heir: heir
      ])
    end

    {:ok, %{}}
  end

  @impl true
  def handle_call({:commit, client_id, seq, frame_wire}, _from, state) do
    {last_seq, chain} =
      case :ets.lookup(@table, <<client_id::64>>) do
        [{_, {:sync_meta, ls, ch}}] -> {ls, ch}
        [] -> {0, Smalt.Sync.Receipt.empty_chain()}
      end

    if seq <= last_seq do
      {:reply, {:error, :seq_regression}, state}
    else
      key = <<client_id::64, seq::64>>
      new_chain = Smalt.Sync.Receipt.absorb(chain, frame_wire)

      # Frame row + meta row in ONE insert: atomic and isolated for readers.
      :ets.insert(@table, [
        {key, frame_wire},
        {<<client_id::64>>, {:sync_meta, seq, new_chain}}
      ])

      journal(key, frame_wire)
      {:reply, {:ok, %{seq: seq, last_seq: seq, chain: new_chain}}, state}
    end
  end

  defp journal(key, frame_wire) do
    case Application.get_env(:smalt, :journal_sink_dir) do
      nil ->
        :ok

      _dir ->
        try do
          case Smalt.Storage.JournalSink.append(
                 Smalt.Storage.JournalSink,
                 @journal_evt_sync,
                 0,
                 key,
                 frame_wire
               ) do
            {:ok, _seq} -> :ok
            {:error, reason} -> log_append_failure("journal append failed", reason)
          end
        rescue
          e -> log_append_failure("journal append failed", e)
        catch
          :exit, reason -> log_append_failure("journal append failed (sink down)", reason)
        end
    end
  end

  defp log_append_failure(msg, reason) do
    class = Smalt.SafeLog.reason_class(reason)
    Logger.warning("Smalt.Sync.Store: #{msg} (reason_class=#{inspect(class)})")
    {:error, {:journal_append_failed, class}}
  end
end
