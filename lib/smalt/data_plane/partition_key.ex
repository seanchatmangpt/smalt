defmodule Smalt.DataPlane.PartitionKey do
  @moduledoc """
  Cosmos DB partition-key header parsing and enforcement.

  A collection partition key is defined by JSON pointer paths (e.g. `["/tenantId"]`).
  The request header `x-ms-documentdb-partitionkey` must be a JSON array with
  exactly one non-empty string element matching the value extracted from the
  document at the collection's partition key path.
  """

  require Logger

  @header "x-ms-documentdb-partitionkey"

  @doc """
  Parses the `x-ms-documentdb-partitionkey` header value.

  Accepts a JSON array with exactly one element: a non-empty string, a
  number, or a boolean (real Cosmos pk values are type-aware; numbers and
  booleans are normalized with `to_string/1`, the same normalization
  `extract/2` applies to non-binary doc values). A JSON `null` element is
  NOT accepted (undefined-key semantics — pinned divergence):

      iex> parse(~s(["acme"]))
      {:ok, "acme"}

      iex> parse(~s([7]))
      {:ok, "7"}

      iex> parse(~s([true]))
      {:ok, "true"}

      iex> parse("[]")
      :error
  """
  @spec parse(term()) :: {:ok, String.t()} | :error
  def parse(value) do
    case parse_parts(value) do
      {:ok, [single]} -> {:ok, single}
      _ -> :error
    end
  end

  @doc """
  Parses the `x-ms-documentdb-partitionkey` header value as a 1..3 element list
  (supporting both single-path Hash and hierarchical MultiHash v2 partition keys).
  """
  @spec parse_parts(term()) :: {:ok, [String.t()]} | :error
  def parse_parts(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, list} when is_list(list) and length(list) in 1..3 ->
        normalize_parts(list, [])

      _ ->
        :error
    end
  rescue
    Jason.DecodeError ->
      :error

    ArgumentError ->
      :error

    e ->
      Logger.warning("partition_key parse_parts failed unexpectedly: #{inspect(e.__struct__)}")
      :error
  end

  def parse_parts(_), do: :error

  defp normalize_parts([], acc), do: {:ok, Enum.reverse(acc)}

  defp normalize_parts([h | t], acc) when is_binary(h) and h != "" do
    normalize_parts(t, [h | acc])
  end

  defp normalize_parts([h | t], acc) when is_number(h) or is_boolean(h) do
    normalize_parts(t, [to_string(h) | acc])
  end

  defp normalize_parts(_, _acc), do: :error

  @doc """
  Extracts the partition key value from a document given JSON-pointer style
  paths (e.g. `["/tenantId", "/a/b"]`). Returns the first present path's value.
  """
  @spec extract(map(), [String.t()]) :: String.t() | nil
  def extract(doc, paths) when is_map(doc) and is_list(paths) do
    Enum.find_value(paths, fn path ->
      case path_value(doc, path) do
        nil -> nil
        val when is_binary(val) -> val
        val -> to_string(val)
      end
    end)
  end

  @doc """
  Extracts all partition key parts from a document in path order (supporting
  both single-path and hierarchical MultiHash partition keys). Returns
  `{:ok, [String.t()]}` when every path is present, or `:error` if any path
  is missing or `paths` is empty.
  """
  @spec extract_parts(map(), [String.t()]) :: {:ok, [String.t()]} | :error
  def extract_parts(doc, paths) when is_map(doc) and is_list(paths) and paths != [] do
    parts =
      Enum.reduce_while(paths, [], fn path, acc ->
        case path_value(doc, path) do
          nil -> {:halt, :error}
          val when is_binary(val) and val != "" -> {:cont, [val | acc]}
          val when is_number(val) or is_boolean(val) -> {:cont, [to_string(val) | acc]}
          _ -> {:halt, :error}
        end
      end)

    case parts do
      :error -> :error
      list -> {:ok, Enum.reverse(list)}
    end
  end

  def extract_parts(_, _), do: :error

  @doc """
  Enforces the partition-key contract for a document operation.

    * `pk_meta` is `nil` (no partition key defined) → `:ok`
    * header missing, unparseable, or mismatched against the doc's pk value
      → `{:error, 400, "BadRequest"}`

  `pk_meta` is expected as `%{"paths" => ["/tenantId"]}`.
  """
  @spec enforce(map() | nil, map() | nil) :: :ok | {:error, 400, String.t()}
  def enforce(nil, nil), do: :ok
  def enforce(nil, _pk_meta), do: {:error, 400, "BadRequest"}
  def enforce(_doc, nil), do: :ok

  def enforce(doc, pk_meta) when is_map(doc) and is_map(pk_meta) do
    enforce(Map.get(doc, "__pk_header__"), doc, pk_meta)
  end

  @doc """
  Enforces the partition-key contract given the raw header value, the document,
  and the container's pk meta (`%{"paths" => [...]}` or nil).

  No partition key defined on the container → `:ok`. Otherwise the header must
  parse and equal the pk value extracted from the document.
  """
  @spec enforce(String.t() | nil, map() | nil, map() | nil) ::
          :ok | {:error, 400, String.t()}
  def enforce(_header_raw, _doc, nil), do: :ok

  # Container defined with an EMPTY partition-key path list (create_collection
  # without a partitionKey body): header not required, matching real Cosmos
  # (a container without a pk definition accepts headerless docs).
  def enforce(_header_raw, _doc, %{"paths" => []}), do: :ok

  def enforce(_header_raw, nil, _pk_meta), do: :ok

  def enforce(header_raw, doc, pk_meta) when is_map(doc) and is_map(pk_meta) do
    paths = Map.get(pk_meta, "paths", [])

    case paths do
      [] ->
        :ok

      _ ->
        with {:ok, header_parts} <- parse_header_parts(header_raw),
             true <- length(header_parts) == length(paths),
             {:ok, doc_parts} <- extract_parts(doc, paths),
             true <- doc_parts == header_parts do
          :ok
        else
          _ -> {:error, 400, "BadRequest"}
        end
    end
  end

  defp parse_header_parts(nil), do: :error
  defp parse_header_parts(raw), do: parse_parts(raw)

  # Internal: resolve a JSON-pointer path ("/tenantId" or "/a/b") in a doc.
  defp path_value(doc, path) do
    segments =
      path
      |> String.trim_leading("/")
      |> String.split("/", parts: :infinity)

    Enum.reduce(segments, doc, fn
      seg, acc when is_map(acc) -> Map.get(acc, seg)
      _seg, _acc -> nil
    end)
  end

  @doc false
  def header_name, do: @header
end
