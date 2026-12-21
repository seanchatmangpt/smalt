defmodule Smalt.Aoq.Replication.Replicator do
  @moduledoc """
  Source side of the S21 replication fabric: `replicate/2` turns source
  entries into an AoQ stream of chain-linked frames and pushes them at a
  replication node over real loopback UDP (one AoQ frame per datagram).

  Each entry becomes one AoQ DATA frame (epoch 0, seq = chain seq) whose
  body is the stream prefix `0` (aoq:stream-data) followed by an s21
  segment (`Smalt.Aoq.Replication.Chain.segment/4`). The replicator walks
  the chain itself — genesis `Chain.zero()` prev, then each link's
  digest — so the wire stream is exactly the continuity claim the target
  node verifies.
  """

  alias Smalt.Aoq.Frame
  alias Smalt.Aoq.Replication.Chain

  @doc """
  Replicates `entries` (list of bodies, ≥1 byte each) to the node
  endpoint at `{host, port}`, producing the chain-linked AoQ stream.

  Returns `{:ok, %{source_id:, sent: n, head: raw32}}` — `head` is the
  final chain root the target node's head MUST equal after applying the
  whole stream — or a typed refusal: `{:error, :empty_entries}` for an
  empty list, `{:error, {:empty_body, index}}` when an entry body is
  empty, `{:error, {:send_failed, reason}}` on a datagram send refusal.
  """
  @spec replicate([binary()], {term(), :inet.port_number()}, keyword()) ::
          {:ok,
           %{
             source_id: Chain.source_id(),
             sent: non_neg_integer(),
             head: <<_::256>>,
             lease_epoch: non_neg_integer(),
             last_seq: non_neg_integer()
           }}
          | {:error,
             :empty_entries
             | {:empty_body, non_neg_integer()}
             | {:send_failed, term()}
             | {0xE104, :duplicate_sequence}
             | {:state_corrupt, term()}}
  def replicate(entries, {host, port} = hp, opts \\ []) when is_list(entries) do
    source_id = Keyword.get(opts, :source_id, "s21.src.node-a")

    with {:ok, stream} <- build_stream(entries, source_id, opts),
         {:ok, sock} <- :gen_udp.open(0, [:binary]) do
      try do
        case push_stream(sock, stream.frames, hp) do
          :ok ->
            {:ok,
             %{
               source_id: source_id,
               sent: length(entries),
               head: stream.head,
               lease_epoch: stream.lease_epoch,
               last_seq: stream.last_seq
             }}

          err ->
            err
        end
      after
        :gen_udp.close(sock)
      end
    end
  end

  @doc """
  Builds the chain-linked AoQ stream WITHOUT sending: returns
  `{:ok, %{frames: [iolist], head: raw32, segments: [binary], lease_epoch: u64, last_seq: u64}}`
  or a typed refusal (`:empty_entries`, `{:empty_body, index}`,
  `{0xE104, :duplicate_sequence}`). Exposed for the mutated-byte court
  and cold-restart replay court.
  """
  @spec build_stream([binary()], Chain.source_id(), keyword()) ::
          {:ok,
           %{
             frames: [iolist()],
             head: <<_::256>>,
             segments: [binary()],
             lease_epoch: non_neg_integer(),
             last_seq: non_neg_integer()
           }}
          | {:error,
             :empty_entries
             | {:empty_body, non_neg_integer()}
             | {0xE104, :duplicate_sequence}
             | {:state_corrupt, term()}}
  def build_stream(entries, source_id, opts \\ []) do
    case entries do
      [] ->
        {:error, :empty_entries}

      _ ->
        case empty_at(entries) do
          nil ->
            state_path = Keyword.get(opts, :state_path, default_state_path(source_id))
            persist? = Keyword.get(opts, :persist, true)

            with {:ok, {last_epoch, last_seq}} <- load_state(state_path),
                 lease_epoch = Keyword.get(opts, :lease_epoch, last_epoch + 1),
                 start_seq = Keyword.get(opts, :start_seq, last_seq + 1),
                 :ok <- check_monotonic({lease_epoch, start_seq}, {last_epoch, last_seq}) do
              key_id = Keyword.get(opts, :key_id, lease_epoch)
              wire_epoch = Keyword.get(opts, :epoch, 0)

              {frames, segments, head, final_seq} =
                Enum.reduce(entries, {[], [], Chain.zero(), start_seq - 1}, fn body,
                                                                               {fs, segs, prev,
                                                                                curr_seq} ->
                  seq = curr_seq + 1
                  {:ok, seg} = Chain.segment(seq, prev, body, source_id)

                  {:ok, frame} =
                    Frame.encode_frame(
                      %Frame{
                        epoch: wire_epoch,
                        key_id: key_id,
                        frame_ordinal: seq,
                        seq: seq
                      },
                      <<0>> <> seg
                    ) # AOQ-FENCE-OK: stream-prefix <> segment (egress law)

                  {fs ++ [frame], segs ++ [seg],
                   Chain.link(prev, seq, Chain.data_hash(body), source_id), seq}
                end)

              if persist? do
                :ok = save_state(state_path, lease_epoch, final_seq)
              end

              {:ok,
               %{
                 frames: frames,
                 head: head,
                 segments: segments,
                 lease_epoch: lease_epoch,
                 last_seq: final_seq
               }}
            end

          idx ->
            {:error, {:empty_body, idx}}
        end
    end
  end

  @doc """
  Loads the persisted monotonic `{lease_epoch, frame_seq}` pair from
  `state_path`. Returns `{:ok, {0, 0}}` if the state file does not yet exist.
  """
  @spec load_state(Path.t()) ::
          {:ok, {non_neg_integer(), non_neg_integer()}} | {:error, {:state_corrupt, term()}}
  def load_state(state_path) do
    case File.read(state_path) do
      {:ok, <<lease_epoch::unsigned-64-little, frame_seq::unsigned-64-little>>} ->
        {:ok, {lease_epoch, frame_seq}}

      {:ok, other} ->
        {:error, {:state_corrupt, {:unexpected_size, byte_size(other)}}}

      {:error, :enoent} ->
        {:ok, {0, 0}}

      {:error, reason} ->
        {:error, {:state_corrupt, reason}}
    end
  end

  @doc """
  Typed spoliation classifier: `{:spoliation, _}` envelopes are
  spoliation, everything else is not. Single shared definition so the
  node endpoint, the tests, and any future gate agree.
  """
  @spec spoliation?(term()) :: boolean()
  def spoliation?({:spoliation, _}), do: true
  def spoliation?(_), do: false

  # ── internals ──────────────────────────────────────────────────────

  defp empty_at(entries), do: empty_at(entries, 0)

  defp empty_at([], _i), do: nil
  defp empty_at([<<>> | _], i), do: i
  defp empty_at([_ | rest], i), do: empty_at(rest, i + 1)

  defp push_stream(sock, frames, {host, port}) do
    Enum.reduce_while(frames, :ok, fn frame, :ok ->
      case :gen_udp.send(sock, host, port, frame) do
        :ok -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, {:send_failed, reason}}}
      end
    end)
  end

  defp default_state_path(source_id) do
    Path.join(System.tmp_dir!(), "smalt_replicator_state_#{:erlang.phash2(source_id)}.bin")
  end

  defp check_monotonic({epoch, seq}, {last_epoch, last_seq})
       when is_integer(epoch) and epoch >= 0 and is_integer(seq) and seq >= 0 do
    if epoch > last_epoch or (epoch == last_epoch and seq > last_seq) do
      :ok
    else
      {:error, {0xE104, :duplicate_sequence}}
    end
  end

  defp check_monotonic(_curr, _last), do: {:error, {0xE104, :duplicate_sequence}}

  defp save_state(state_path, lease_epoch, frame_seq) do
    dir = Path.dirname(state_path)
    File.mkdir_p!(dir)
    tmp_path = "#{state_path}.tmp.#{:erlang.unique_integer([:positive])}"
    payload = <<lease_epoch::unsigned-64-little, frame_seq::unsigned-64-little>>
    File.write!(tmp_path, payload)
    File.rename!(tmp_path, state_path)
    :ok
  end
end
