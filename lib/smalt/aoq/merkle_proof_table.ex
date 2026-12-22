defmodule Smalt.Aoq.MerkleProofTable do
  @moduledoc """
  Exact `SHA-512` detached Merkle proof byte table for AoQ batch sizes.

  Each Merkle proof sibling is a full 64-byte `SHA-512` digest (`ceil(log2(N)) * 64 B`):
  - `N = 10`    -> depth `4`  -> `256 B`
  - `N = 64`    -> depth `6`  -> `384 B`
  - `N = 128`   -> depth `7`  -> `448 B`
  - `N = 256`   -> depth `8`  -> `512 B`
  - `N = 1_024` -> depth `10` -> `640 B`
  """

  @digest_bytes 64

  @entries %{
    10 => {4, 256},
    64 => {6, 384},
    128 => {7, 448},
    256 => {8, 512},
    1_024 => {10, 640}
  }

  @supported_sizes [10, 64, 128, 256, 1_024]

  @type batch_size :: 10 | 64 | 128 | 256 | 1_024
  @type depth :: 4 | 6 | 7 | 8 | 10
  @type proof_bytes :: 256 | 384 | 448 | 512 | 640
  @type entry :: %{
          batch_size: batch_size(),
          depth: depth(),
          proof_bytes: proof_bytes()
        }
  @type error_reason :: :unsupported_batch_size

  @doc """
  Returns the `SHA-512` digest size in bytes (`64`).
  """
  @spec digest_bytes() :: 64
  def digest_bytes, do: @digest_bytes

  @doc """
  Returns the supported batch sizes in ascending order.
  """
  @spec supported_sizes() :: [batch_size()]
  def supported_sizes, do: @supported_sizes

  @doc """
  Returns the full ordered table of `{batch_size, depth, proof_bytes}` entries.
  """
  @spec table() :: [entry()]
  def table do
    Enum.map(@supported_sizes, fn size ->
      {depth, bytes} = Map.fetch!(@entries, size)
      %{batch_size: size, depth: depth, proof_bytes: bytes}
    end)
  end

  @doc """
  Returns the Merkle proof depth (`ceil(log2(N))`) for a supported batch size `N`.
  """
  @spec depth_for(term()) :: {:ok, depth()} | {:error, error_reason()}
  def depth_for(n) when is_map_key(@entries, n) do
    {depth, _bytes} = Map.fetch!(@entries, n)
    {:ok, depth}
  end

  def depth_for(_), do: {:error, :unsupported_batch_size}

  @doc """
  Returns the exact detached `SHA-512` Merkle proof size in bytes for a supported batch size `N`.
  """
  @spec proof_bytes_for(term()) :: {:ok, proof_bytes()} | {:error, error_reason()}
  def proof_bytes_for(n) when is_map_key(@entries, n) do
    {_depth, bytes} = Map.fetch!(@entries, n)
    {:ok, bytes}
  end

  def proof_bytes_for(_), do: {:error, :unsupported_batch_size}

  @doc """
  Returns the exact detached `SHA-512` Merkle proof size in bytes for a supported batch size `N`,
  raising `ArgumentError` if `N` is not in the table.
  """
  @spec proof_bytes!(batch_size()) :: proof_bytes()
  def proof_bytes!(n) do
    case proof_bytes_for(n) do
      {:ok, bytes} ->
        bytes

      {:error, :unsupported_batch_size} ->
        raise ArgumentError,
              "unsupported batch size #{inspect(n)}; expected one of #{inspect(@supported_sizes)}"
    end
  end
end
