defmodule Smalt.DataPlane.Cosmos.Accounts do
  # T09 cosmos split (lane L10, v26.10.29): account-level face over the Cosmos
  # engine (`Smalt.DataPlane.Cosmos`). Delegation is in-process and total —
  # wire behavior byte-identical with the pre-split engine.
  @moduledoc """
  Cosmos account-level face (store readiness).

  One of the T09 aggregate faces (Accounts / Databases / Containers / Docs)
  over `Smalt.DataPlane.Cosmos`; every entry point forwards to the engine,
  which remains the wire-semantics owner.
  """

  defdelegate store_ready?(), to: Smalt.DataPlane.Cosmos
end

defmodule Smalt.DataPlane.Cosmos.Containers do
  # T09 cosmos split (lane L10, v26.10.29): container-level face over the
  # Cosmos engine (`Smalt.DataPlane.Cosmos`), including the container-child
  # script/UDF/trigger surfaces (typed refusals). Delegation is in-process
  # and total — wire behavior byte-identical with the pre-split engine.
  @moduledoc """
  Cosmos container face (create / replace / list / meta / rid, analytical
  store, partition-key ranges, script refusals).
  """

  defdelegate create_collection(db, coll, body, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate replace_collection(db, coll, body, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate list_collections(db, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate partition_key_ranges(db, coll, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate define_container(db, coll, paths), to: Smalt.DataPlane.Cosmos
  defdelegate container_meta(db, coll, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate container_meta_checked(db, coll, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate effective_ttl(db, coll), to: Smalt.DataPlane.Cosmos
  defdelegate analytical_store_sweep(db, coll), to: Smalt.DataPlane.Cosmos
  defdelegate delete_collection(db, coll, headers), to: Smalt.DataPlane.Cosmos
  defdelegate drop_container(db, coll), to: Smalt.DataPlane.Cosmos
  defdelegate coll_rid(db, coll), to: Smalt.DataPlane.Cosmos
  defdelegate list_sprocs(db, coll, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate create_sproc(db, coll, body, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate execute_sproc(db, coll, name, args, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate get_sproc(db, coll, name, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate replace_sproc(db, coll, name, body, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate delete_sproc(db, coll, name, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate list_udfs(db, coll), to: Smalt.DataPlane.Cosmos
  defdelegate put_udf(db, coll, name, body), to: Smalt.DataPlane.Cosmos
  defdelegate get_udf(db, coll, name), to: Smalt.DataPlane.Cosmos
  defdelegate delete_udf(db, coll, name), to: Smalt.DataPlane.Cosmos
  defdelegate list_triggers(db, coll), to: Smalt.DataPlane.Cosmos
  defdelegate put_trigger(db, coll, name, body), to: Smalt.DataPlane.Cosmos
  defdelegate get_trigger(db, coll, name), to: Smalt.DataPlane.Cosmos
  defdelegate delete_trigger(db, coll, name), to: Smalt.DataPlane.Cosmos
end

defmodule Smalt.DataPlane.Cosmos.Databases do
  # T09 cosmos split (lane L10, v26.10.29): database-level face over the
  # Cosmos engine (`Smalt.DataPlane.Cosmos`). Delegation is in-process and
  # total — wire behavior byte-identical with the pre-split engine.
  @moduledoc """
  Cosmos database face (create / list / delete, rid derivation).
  """

  defdelegate create_db(db, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate list_dbs(headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate delete_database(db, headers), to: Smalt.DataPlane.Cosmos
  defdelegate drop_db(db), to: Smalt.DataPlane.Cosmos
  defdelegate db_rid(db), to: Smalt.DataPlane.Cosmos
end

defmodule Smalt.DataPlane.Cosmos.Docs do
  # T09 cosmos split (lane L10, v26.10.29): document-level face over the
  # Cosmos engine (`Smalt.DataPlane.Cosmos`) — CRUD, bulk, query, change
  # feed + continuation tokens, list feed, rid derivation. Delegation is
  # in-process and total — wire behavior byte-identical with the pre-split
  # engine.
  @moduledoc """
  Cosmos document face (CRUD, bulk, query, change feed, list feed).
  """

  defdelegate create_doc(db, coll, body, headers), to: Smalt.DataPlane.Cosmos
  defdelegate get_doc(db, coll, doc_id, headers), to: Smalt.DataPlane.Cosmos
  defdelegate put_doc(db, coll, doc_id, body, headers), to: Smalt.DataPlane.Cosmos
  defdelegate patch_doc(db, coll, doc_id, ops, headers), to: Smalt.DataPlane.Cosmos
  defdelegate delete_doc(db, coll, doc_id, headers), to: Smalt.DataPlane.Cosmos
  defdelegate bulk_operations(db, coll, ops, headers), to: Smalt.DataPlane.Cosmos
  defdelegate list_docs(db, coll, prefix \\ "", headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate query_docs(db, coll, body, headers), to: Smalt.DataPlane.Cosmos
  defdelegate change_feed_cursor(db, coll, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate change_feed(db, coll, params \\ %{}, headers \\ %{}), to: Smalt.DataPlane.Cosmos
  defdelegate doc_rid(db, coll, id), to: Smalt.DataPlane.Cosmos
end

defmodule Smalt.DataPlane.Cosmos.Auth do
  # T09 cosmos split (lane L10, v26.10.29 window): master-key string-to-sign
  # moved verbatim from `Smalt.DataPlane.Cosmos` (the authorize / master_key /
  # master_sig / valid_master_sig? / unauthorized closure). The Cosmos engine
  # delegates through `Cosmos.Auth.authorize/4`; wire behavior is
  # byte-identical — same auth_mode gate, same URI-decode, same HMAC over the
  # same five-member string-to-sign.
  @moduledoc """
  Cosmos master-key authorization: the real Cosmos string-to-sign.

  Sig is `Base64(HMAC-SHA256(master_key, string-to-sign))` over
  `verb / resource type / resource link / lowercased x-ms-date / two empty
  members`, newline-joined. Only consulted when `auth_mode == :enforce` AND
  `:cosmos_master_key` is set; non-master Authorization schemes (Bearer) pass
  through untouched.
  """

  alias Smalt.DataPlane.ConditionalHeaders

  @request_charge "1.0"
  @default_emulator_key "C2y6yDjf5/R+ob0N8A7Cgv30VRDJIWEHLM+4QDU5DE2nQ9nDuVTqobD4b8mGGyPMbIZnqyMsEcaGQy67XIw/Jw=="

  # Master-key Authorization validation, :enforce auth_mode only (Bearer and
  # anonymous paths untouched).
  def authorize(verb, resource_type, resource_link, headers) do
    if Application.get_env(:smalt, :auth_mode) == :enforce do
      case master_key() do
        nil ->
          :ok

        key ->
          case ConditionalHeaders.header(headers || %{}, "authorization") do
            nil ->
              :ok

            raw ->
              case master_sig(raw) do
                nil ->
                  :ok

                sig ->
                  if valid_wire_master_sig?(verb, resource_type, resource_link, headers, sig, key),
                    do: :ok,
                    else: {:halt, unauthorized()}
              end
          end
      end
    else
      :ok
    end
  end

  @doc """
  Verifies a Cosmos master-key Authorization header on a `Plug.Conn` (called by
  `Smalt.Auth.Bearer` in `:enforce` mode for `/dbs*` requests). Returns `:ok`
  or `{:refuse, "Unauthorized", reason}`.
  """
  def verify_conn(%Plug.Conn{} = conn) do
    headers = Map.new(conn.req_headers)
    key = master_key() || @default_emulator_key
    raw = ConditionalHeaders.header(headers, "authorization")

    case master_sig(raw) do
      nil ->
        {:refuse, "Unauthorized", "MalformedCosmosMasterAuthHeader"}

      sig ->
        {resource_type, resource_link} = resource_from_path(conn.path_info)
        verb = String.downcase(conn.method)

        if valid_wire_master_sig?(verb, resource_type, resource_link, headers, sig, key) do
          :ok
        else
          {:refuse, "Unauthorized", "InvalidCosmosMasterSignature"}
        end
    end
  end

  @doc """
  Derives `{resource_type, resource_link}` from `/dbs...` path segments per the
  Azure Cosmos DB REST API specification.
  """
  def resource_from_path(["dbs", db, "colls", coll, "docs", "_changes"]) do
    {"docs", "dbs/#{db}/colls/#{coll}"}
  end

  def resource_from_path(["dbs" | _] = segments) do
    decoded = Enum.map(segments, &URI.decode/1)

    if rem(length(decoded), 2) == 1 do
      {prefix, [resource_type]} = Enum.split(decoded, -1)
      {String.downcase(resource_type), Enum.join(prefix, "/")}
    else
      resource_type = Enum.at(decoded, -2)
      {String.downcase(resource_type), Enum.join(decoded, "/")}
    end
  end

  def resource_from_path(_), do: {"", ""}

  # :cosmos_master_key resolution: app env first, then SMALT_COSMOS_KEY env var.
  def master_key do
    case Application.get_env(:smalt, :cosmos_master_key) || System.get_env("SMALT_COSMOS_KEY") do
      key when is_binary(key) and key != "" -> key
      _ -> nil
    end
  end

  # Authorization header wire form is URL-encoded:
  # "type%3dmaster%26ver%3d1.0%26sig%3d<base64>". Uses :rfc3986 query decoding
  # so '+' in Base64 signatures is preserved (never turned into a space).
  def master_sig(raw) when is_binary(raw) do
    case URI.decode_query(URI.decode(raw), %{}, :rfc3986) do
      %{"type" => "master", "sig" => sig} when is_binary(sig) and sig != "" -> sig
      _ -> nil
    end
  end

  def master_sig(_), do: nil

  def string_to_sign(verb, resource_type, resource_link, headers) do
    date = ConditionalHeaders.header(headers || %{}, "x-ms-date") || ""
    # Real Azure Cosmos signs the UPPERCASE verb as transmitted on the wire
    # (KD-G19); the call sites pass lowercase atoms (:get/:post), so upcase here.
    "#{verb |> Atom.to_string() |> String.upcase()}\n#{resource_type}\n#{resource_link}\n#{String.downcase(date)}\n\n"
  end

  def valid_master_sig?(verb, resource_type, resource_link, headers, sig, key) do
    string_to_sign = string_to_sign(verb, resource_type, resource_link, headers)

    case Base.decode64(sig) do
      {:ok, provided} ->
        expected = :crypto.mac(:hmac, :sha256, key, string_to_sign)
        Plug.Crypto.secure_compare(provided, expected)

      :error ->
        false
    end
  end

  @doc """
  Wire master-key verification: validates HMAC-SHA256 using the Azure Cosmos DB
  REST spec (lowercase verb, base64-decoded master key) as well as the legacy
  uppercase-verb form. Always constant-time compared against the real key.
  """
  def valid_wire_master_sig?(verb, resource_type, resource_link, headers, sig, key) do
    case Base.decode64(sig) do
      {:ok, provided} ->
        date = ConditionalHeaders.header(headers || %{}, "x-ms-date") || ""
        verb_str = if is_atom(verb), do: Atom.to_string(verb), else: to_string(verb)
        rt = String.downcase(to_string(resource_type))
        lower_sts = "#{String.downcase(verb_str)}\n#{rt}\n#{resource_link}\n#{String.downcase(date)}\n\n"
        upper_sts = "#{String.upcase(verb_str)}\n#{rt}\n#{resource_link}\n#{String.downcase(date)}\n\n"

        keys =
          case Base.decode64(key) do
            {:ok, decoded} when byte_size(decoded) > 0 -> [decoded, key]
            _ -> [key]
          end

        Enum.any?(keys, fn k ->
          Plug.Crypto.secure_compare(provided, :crypto.mac(:hmac, :sha256, k, lower_sts)) or
            Plug.Crypto.secure_compare(provided, :crypto.mac(:hmac, :sha256, k, upper_sts))
        end)

      :error ->
        false
    end
  end

  def unauthorized do
    {:ok, 401, %{"x-ms-request-charge" => @request_charge},
     %{
       "code" => "Unauthorized",
       "message" =>
         "The input authorization token can't serve the request. Please check that the expected payload is built as per the documentation."
     }}
  end
end
