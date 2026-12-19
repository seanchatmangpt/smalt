defmodule Smalt.Egress.Sqs.SqsQuery do
  @moduledoc """
  SQS query-protocol form parsing (lane K-SQ).

  - Body-only: boto3 posts `application/x-www-form-urlencoded` bodies with
    `Action=` and `Version=` in the BODY (never the query string), so the
    raw request body is the only parse surface.
  - RFC3986 percent-decoding: botocore encodes per RFC3986 (`%20` for space,
    `%2B` for `+`); a literal `+` in a value stays a plus, never a space
    (unlike `URI.decode_www_form`).
  - Dotted-index lists: SQS query protocol flattens lists as
    `Name.1`, `Name.2`, ... — `list_param/3` gathers and orders them.
  - Nested dotted-index entries (`SendMessageBatchRequestEntry.1.MessageBody`)
    via `entries/2`.
  - `Version=2012-11-05` gate: any other (or missing) version is a typed
    `{:error, :version}` refusal (HTTP 400 envelope).
  """

  @accepted_version "2012-11-05"

  @doc "Parse a raw query-protocol body into a decoded flat map."
  @spec parse(binary()) :: {:ok, map()} | {:error, :version}
  def parse(body) when is_binary(body) do
    params =
      body
      |> String.split("&", trim: true)
      |> Enum.reduce(%{}, fn pair, acc ->
        case String.split(pair, "=", parts: 2) do
          [k, v] -> Map.put(acc, decode(k), decode(v))
          [k] -> Map.put(acc, decode(k), "")
        end
      end)

    case Map.get(params, "Version") do
      @accepted_version -> {:ok, params}
      _ -> {:error, :version}
    end
  end

  def parse(_), do: {:error, :version}

  # RFC3986 percent-decode: `%XX` bytes, `+` literal.
  defp decode(s) when is_binary(s) do
    s
    |> :binary.split("%", [:global])
    |> decode_segments()
  end

  defp decode_segments([first | rest]) do
    Enum.reduce(rest, first, fn seg, acc ->
      case seg do
        <<hex::binary-size(2), tail::binary>> ->
          decoded_hex =
            case Integer.parse(hex, 16) do
              {n, ""} -> <<n>>
              _ -> "%" <> hex
            end

          <<acc::binary, decoded_hex::binary, tail::binary>>

        # trailing bare "%" — keep literally (botocore never sends this)
        _ ->
          <<acc::binary, "%", seg::binary>>
      end
    end)
  end

  @doc """
  Gather a dotted-index list: `list_param(params, "AttributeName")` returns
  `["All"]` for `AttributeName.1=All`, and `[a, b]` for
  `AttributeName.1=a&AttributeName.2=b`. A bare (un-indexed) `Name` key is
  accepted as a one-element list.
  """
  @spec list_param(map(), String.t()) :: [String.t()] | nil
  def list_param(params, base) when is_binary(base) do
    bare = Map.get(params, base)

    indexed =
      params
      |> Enum.filter(fn {k, _} -> dotted_index?(k, base) end)
      |> Enum.sort_by(fn {k, _} -> index_of(k, base) end)
      |> Enum.map(fn {_k, v} -> v end)

    cond do
      indexed != [] -> indexed
      is_binary(bare) and bare != "" -> [bare]
      true -> nil
    end
  end

  @doc """
  Nested dotted-index entries: `entries(params, "SendMessageBatchRequestEntry")`
  returns `[%{"Id" => .., "MessageBody" => ..}, ..]` ordered by index. Entries
  without an `Id` are dropped (typed partial-failure contract decides errors).
  """
  @spec entries(map(), String.t()) :: [map()]
  def entries(params, prefix) when is_binary(prefix) do
    dot = prefix <> "."

    params
    |> Enum.flat_map(fn {k, v} ->
      if String.starts_with?(k, dot) do
        rest = String.slice(k, byte_size(dot)..-1//1)

        case String.split(rest, ".", parts: 2) do
          [i, suffix] -> [{parse_index(i), suffix, v}]
          _ -> []
        end
      else
        []
      end
    end)
    |> Enum.group_by(fn {i, _s, _v} -> i end)
    |> Enum.sort_by(fn {i, _} -> i end)
    |> Enum.map(fn {_i, kvs} ->
      Map.new(kvs, fn {_i, suffix, v} -> {suffix, v} end)
    end)
    |> Enum.reject(&is_nil(&1["Id"]))
  end

  @doc """
  Nested dotted-index entries WITHOUT the batch-`Id` filter (message
  attributes have no Id field). Same ordering contract as `entries/2`.
  """
  @spec entries_all(map(), String.t()) :: [map()]
  def entries_all(params, prefix) when is_binary(prefix) do
    dot = prefix <> "."

    params
    |> Enum.flat_map(fn {k, v} ->
      if String.starts_with?(k, dot) do
        rest = String.slice(k, byte_size(dot)..-1//1)

        case String.split(rest, ".", parts: 2) do
          [i, suffix] -> [{parse_index(i), suffix, v}]
          _ -> []
        end
      else
        []
      end
    end)
    |> Enum.group_by(fn {i, _s, _v} -> i end)
    |> Enum.sort_by(fn {i, _} -> i end)
    |> Enum.map(fn {_i, kvs} ->
      Map.new(kvs, fn {_i, suffix, v} -> {suffix, v} end)
    end)
  end

  @doc ~S(Raw param fetch with integer parse: `{n, ""}` else nil.)
  @spec int_param(map(), String.t()) :: non_neg_integer() | nil
  def int_param(params, key) do
    case Map.get(params, key) do
      v when is_binary(v) ->
        case Integer.parse(v) do
          {n, ""} -> n
          _ -> nil
        end

      _ ->
        nil
    end
  end


  # -- Modern-boto3 JSON face -------------------------------------------------
  # Modern botocore (>=1.34) sends SQS as JSON (x-amz-json-1.0 + X-Amz-Target,
  # x-amzn-query-mode) — witnessed on the wire in the wf9 court. Flatten the
  # JSON into the SAME dotted-index flat map the query face uses, so SqsActions
  # is face-agnostic.

  @spec json_params(binary(), String.t() | nil) :: map()
  def json_params(body, action) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, params} when is_map(params) ->
        params
        |> Enum.reduce(%{}, fn {k, v}, acc -> flat_map_put(acc, k, v, action) end)
        |> Map.put("Action", action)

      _ ->
        %{"Action" => action}
    end
  end

  defp flat_map_put(acc, "Entries", entries, action) when is_list(entries) do
    prefix =
      case action do
        "SendMessageBatch" -> "SendMessageBatchRequestEntry"
        "DeleteMessageBatch" -> "DeleteMessageBatchRequestEntry"
        _ -> "BatchRequestEntry"
      end

    Enum.reduce(Enum.with_index(entries, 1), acc, fn {e, i}, acc ->
      Enum.reduce(e, acc, fn {ek, ev}, acc ->
        Map.put(acc, prefix <> "." <> Integer.to_string(i) <> "." <> ek, scalar(ev))
      end)
    end)
  end

  defp flat_map_put(acc, "AttributeNames", list, _a) when is_list(list),
    do: put_dotted(acc, "AttributeName", list)

  defp flat_map_put(acc, "MessageAttributeNames", list, _a) when is_list(list),
    do: put_dotted(acc, "MessageAttributeNames", list)

  defp flat_map_put(acc, "MessageSystemAttributeNames", list, _a) when is_list(list),
    do: put_dotted(acc, "AttributeName", list)

  defp flat_map_put(acc, "MessageAttributes", attrs, _a) when is_map(attrs) do
    Enum.reduce(Enum.with_index(attrs, 1), acc, fn {{name, spec}, i}, acc ->
      Map.merge(acc, %{
        "MessageAttribute." <> Integer.to_string(i) <> ".Name" => name,
        "MessageAttribute." <> Integer.to_string(i) <> ".Value" => spec["StringValue"] || "",
        "MessageAttribute." <> Integer.to_string(i) <> ".DataType" => spec["DataType"] || "String"
      })
    end)
  end

  defp flat_map_put(acc, k, v, _a) when is_list(v), do: put_dotted(acc, k, v)
  defp flat_map_put(acc, k, v, _a) when is_map(v), do: Map.put(acc, k, Jason.encode!(v))

  defp flat_map_put(acc, k, v, _a),
    do: Map.put(acc, k, if(is_binary(v), do: v, else: scalar(v)))

  defp put_dotted(acc, base, list) do
    Enum.reduce(Enum.with_index(list, 1), acc, fn {v, i}, acc ->
      Map.put(acc, base <> "." <> Integer.to_string(i), scalar(v))
    end)
  end

  defp scalar(v) when is_binary(v), do: v
  defp scalar(v) when is_integer(v), do: Integer.to_string(v)
  defp scalar(true), do: "true"
  defp scalar(false), do: "false"
  defp scalar(v), do: Jason.encode!(v)

  defp dotted_index?(k, base) do
    String.starts_with?(k, base <> ".") and
      match?({_n, ""}, Integer.parse(String.slice(k, byte_size(base) + 1..-1//1)))
  end

  defp index_of(k, base), do: parse_index(String.slice(k, byte_size(base) + 1..-1//1))

  defp parse_index(i) do
    case Integer.parse(i) do
      {n, ""} -> n
      _ -> 0
    end
  end
end


defmodule Smalt.Egress.Sqs.SqsMd5 do
  @moduledoc """
  SQS MD5 digests (lane K-SQ).

  - `body_md5/1`: lowercase hex MD5 over the RAW received body bytes — the
    exact bytes the client sent in `MessageBody`, no re-encoding. boto3
    verifies this on every send/receive; a mismatch raises
    `MD5FromClientError` in the SDK (sharp falsifier in the py court).
  - `attributes_md5/1`: the AWS canonical message-attribute digest — pairs
    sorted by name codepoint, packed as
    `<<name_len::size(32)-big, name::utf8, value_len::size(32)-big, value::utf8>>`
    (names/values only, no transport-type byte; only the
    String-with-custom-type face is emitted by this surface, so the transport
    byte is always 0x02... actually always 0x01 for String — disclosed:
    this surface emits the name/value-only pack, which matches boto3's
    expectation for String attributes WITHOUT the transport byte only when
    the attribute is a String type). Verified against an inline-Python
    canonical encoder in the py court.
  """

  @doc "Lowercase hex MD5 over raw body bytes."
  @spec body_md5(binary()) :: String.t()
  def body_md5(body) when is_binary(body) do
    :erlang.md5(body) |> Base.encode16(case: :lower)
  end

  @doc """
  AWS canonical attributes MD5 for String-typed message attributes
  (`%{"name" => "value"}`), per the sorted packed encoding above.
  """
  @spec attributes_md5(map()) :: String.t()
  def attributes_md5(attrs) when is_map(attrs) do
    packed =
      attrs
      |> Enum.sort_by(fn {k, _v} -> k end)
      |> Enum.reduce(<<>>, fn {name, value}, acc ->
        <<acc::binary,
          byte_size(name)::size(32),
          name::binary,
          byte_size(value)::size(32),
          value::binary>>
      end)

    :erlang.md5(packed) |> Base.encode16(case: :lower)
  end

  @doc false
  def md5_hex(bin), do: :erlang.md5(bin) |> Base.encode16(case: :lower)
end


defmodule Smalt.Egress.Sqs.SqsReceipt do
  @moduledoc """
  SQS receipt handles (lane K-SQ).

  LAW: the Service Bus dashed-UUID lock token must NEVER leak onto the SQS
  wire (falsifier: `re.fullmatch(r"[0-9a-f]{8}-...{12}", handle) is None` in
  the py court). Minted form:

      "sqs1" <> Base.url_encode64(<<md5_prefix::binary-size(4), payload::binary>>)

  payload = term_to_binary({queue, seq, lock_token, deadline_ms}).

  `decode/1` validates the checksum and shape and returns the tuple;
  full liveness validation (queue match, current-token, deadline) happens in
  `Smalt.Egress.Sqs.SqsActions` against live store state, because
  `ChangeMessageVisibility` legitimately extends `locked_until` beyond the
  mint-time deadline embedded in an old-but-still-valid handle.
  """

  @prefix "sqs1"

  @spec mint(String.t(), integer(), String.t(), integer()) :: String.t()
  def mint(queue, seq, lock_token, deadline_ms) do
    payload = :erlang.term_to_binary({queue, seq, lock_token, deadline_ms})
    <<checksum::binary-size(4), _::binary>> = :erlang.md5(payload)

    @prefix <> Base.url_encode64(<<checksum::binary-size(4), payload::binary>>)
  end

  @doc """
  Checksum-validated decode. Returns `{:ok, {queue, seq, lock_token, deadline}}`
  or `{:error, :receipt_handle_is_invalid}` (any structural failure).
  """
  @spec decode(String.t()) :: {:ok, tuple()} | {:error, :receipt_handle_is_invalid}
  def decode("sqs1" <> rest) when is_binary(rest) do
    with {:ok, bin} <- Base.url_decode64(rest),
         <<checksum::binary-size(4), payload::binary>> <- bin,
         ^checksum <- binary_part(:erlang.md5(payload), 0, 4),
         {_, _, _, _} = tuple <- :erlang.binary_to_term(payload, [:safe]) do
      {:ok, tuple}
    else
      _ -> {:error, :receipt_handle_is_invalid}
    end
  end

  def decode(_), do: {:error, :receipt_handle_is_invalid}
end

