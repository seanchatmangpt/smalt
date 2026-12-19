defmodule Smalt.DataPlane.CosmosAuthz do
  @moduledoc """
  Cosmos DB users / permissions / resource tokens (lane w6h, wave-6).

  Real Azure Cosmos DB resource-token model, emulator scale:

  * **Users** — `POST/GET/ routes under /dbs/{db}/users[/{user_id}]`. A user
    is a container for permissions, keyed `(db, user_id)` atomically.
  * **Permissions** — CRUD under `/dbs/{db}/users/{user}/permissions`. A
    permission binds a `resource` (resourceLink, e.g. `dbs/mydb/colls/c`)
    to a `permissionMode` (`Read` | `All`).
  * **Resource token face** — reading a permission (GET, or the directive's
    POST alias on the permission path) returns the record with a `token`
    field: `type=resource&ver=1.0&sig=<opaque>`. The sig is an opaque
    server-minted token stored in the node-local token table (emulator
    scale: token = capability, not an HMAC recomputation — the admission
    decision is the table lookup, which is the real system's semantics:
    token valid iff the server can bind it to a live permission grant).
  * **Admission** — a data-plane request presenting
    `Authorization: type=resource&ver=1.0&sig=<token>` is admitted only when
    the token resolves to a live grant whose resourceLink is a
    segment-boundary prefix of the requested resource AND the
    permissionMode covers the method (Read → GET/HEAD only; All → any
    method). Unknown/expired token or out-of-scope request: typed 401,
    fail-closed (directive-pinned).

  Table ownership (shadow-table law, certificates.ex pattern): tables are
  created lazily with `{:heir, Process.whereis(:init), []}` so they are
  node-permanent regardless of which process first touches them; the exists
  check and the insert of a create are ONE `:ets.insert_new/2` so the
  create-on-existing silent overwrite is structurally impossible.
  """

  @users_table :smalt_cosmos_users
  @perms_table :smalt_cosmos_permissions
  @tokens_table :smalt_cosmos_resource_tokens

  # Resource-token TTL: real Azure resource tokens are bounded by the master
  # key's 1h maximum; the emulator pins 1 hour from mint.
  @token_ttl_ms :timer.hours(1)

  @modes ["Read", "All"]

  @type resp :: {:ok, pos_integer(), map()} | {:error, pos_integer(), map()}

  # ---------------------------------------------------------------------------
  # Tables (shadow-table law)
  # ---------------------------------------------------------------------------

  @doc "Lazily create the users/permissions/tokens tables (heir = :init)."
  @spec ensure_tables :: :ok
  def ensure_tables do
    for t <- [@users_table, @perms_table, @tokens_table] do
      if :ets.info(t) == :undefined do
        heir =
          case Process.whereis(:init) do
            init when is_pid(init) -> [{:heir, init, []}]
            _ -> []
          end

        try do
          :ets.new(
            t,
            heir ++
              [
                :set,
                :public,
                :named_table,
                read_concurrency: true,
                write_concurrency: true
              ]
          )
        rescue
          ArgumentError -> :ok
        end
      end
    end

    :ok
  end

  # ---------------------------------------------------------------------------
  # Users
  # ---------------------------------------------------------------------------

  @doc "POST /dbs/{db}/users — 201 with the user record, 409 on existing id."
  @spec create_user(binary, binary) :: resp
  def create_user(db, user_id) do
    ensure_tables()
    row = new_row(db, user_id, "dbs/#{enc(db)}/users/#{enc(user_id)}/")

    case :ets.insert_new(@users_table, {key(db, user_id), row}) do
      true -> {:ok, 201, with_links(row, db)}
      false -> {:error, 409, conflict("UserConflict", user_id)}
    end
  end

  @doc "GET /dbs/{db}/users — user feed."
  @spec list_users(binary) :: {:ok, map()}
  def list_users(db) do
    ensure_tables()

    users =
      @users_table
      |> :ets.tab2list()
      |> Enum.filter(fn {{d, _}, _} -> d == db end)
      |> Enum.map(fn {_, row} -> with_links(row, db) end)
      |> Enum.sort_by(& &1["id"])

    {:ok, %{"_rid" => rid_for(db), "Users" => users, "_count" => length(users)}}
  end

  @doc "GET /dbs/{db}/users/{user} — 200 or 404."
  @spec get_user(binary, binary) :: resp
  def get_user(db, user_id) do
    ensure_tables()

    case :ets.lookup(@users_table, key(db, user_id)) do
      [{_, row}] -> {:ok, 200, with_links(row, db)}
      [] -> {:error, 404, not_found("NotFound", "Entity with id #{user_id} not found")}
    end
  end

  @doc """
  DELETE /dbs/{db}/users/{user} — 204; cascades the user's permissions and
  their resource tokens (a dead user cannot hold live capability).
  """
  @spec delete_user(binary, binary) :: :ok | resp
  def delete_user(db, user_id) do
    ensure_tables()
    drop_permissions_for(db, user_id)

    case :ets.lookup(@users_table, key(db, user_id)) do
      [{_, _}] ->
        :ets.delete(@users_table, key(db, user_id))
        :ok

      [] ->
        {:error, 404, not_found("NotFound", "Entity with id #{user_id} not found")}
    end
  end

  # ---------------------------------------------------------------------------
  # Permissions
  # ---------------------------------------------------------------------------

  @doc """
  POST /dbs/{db}/users/{user}/permissions — body `{id, permissionMode,
  resource}`. 201 with the record; 409 on existing id; 400 typed on missing
  id/resource or a mode outside `Read|All`; 404 on unknown user.
  """
  @spec create_permission(binary, binary, map()) :: resp
  def create_permission(db, user_id, body) do
    ensure_tables()

    case get_user(db, user_id) do
      {:ok, 200, _} ->
        perm_id = body["id"]
        mode = body["permissionMode"] || "All"
        resource = body["resource"]

        cond do
          not is_binary(perm_id) or perm_id == "" ->
            {:error, 400, bad_request("Required property 'id' is missing")}

          mode not in @modes ->
            {:error, 400, bad_request("permissionMode must be Read or All")}

          not is_binary(resource) or resource == "" ->
            {:error, 400, bad_request("Required property 'resource' is missing")}

          true ->
            row = %{
              "id" => perm_id,
              "permissionMode" => mode,
              "resource" => resource,
              "_rid" => rid_for("#{db}/#{user_id}/#{perm_id}"),
              "_self" => "dbs/#{enc(db)}/users/#{enc(user_id)}/permissions/#{enc(perm_id)}/",
              "_ts" => System.system_time(:second),
              "_etag" => etag()
            }

            case :ets.insert_new(@perms_table, {key(db, user_id, perm_id), row}) do
              true -> {:ok, 201, with_links(row, db)}
              false -> {:error, 409, conflict("PermissionConflict", perm_id)}
            end
        end

      {:error, 404, reason} ->
        {:error, 404, reason}
    end
  end

  @doc "GET /dbs/{db}/users/{user}/permissions — permission feed."
  @spec list_permissions(binary, binary) :: {:ok, map()}
  def list_permissions(db, user_id) do
    ensure_tables()

    with {:ok, _, _} <- get_user(db, user_id) do
      perms =
        @perms_table
        |> :ets.tab2list()
        |> Enum.filter(fn {{d, u, _}, _} -> d == db and u == user_id end)
        |> Enum.map(fn {_, row} -> with_links(row, db) end)
        |> Enum.sort_by(& &1["id"])

      {:ok, %{"_rid" => rid_for("#{db}/#{user_id}"), "Permissions" => perms, "_count" => length(perms)}}
    end
  end

  @doc """
  GET (or POST, directive alias) /dbs/{db}/users/{user}/permissions/{perm} —
  200 with the record PLUS `token` (`type=resource&ver=1.0&sig=...`). The
  token is minted once per permission and stored in the token table with a
  1h expiry; re-reads refresh the mint only after expiry.
  """
  @spec get_permission(binary, binary, binary) :: resp
  def get_permission(db, user_id, perm_id) do
    ensure_tables()

    with {:ok, _, _} <- get_user(db, user_id),
         {:ok, row} <- lookup_permission(db, user_id, perm_id) do
      token = mint_or_refresh_token(db, user_id, perm_id, row)
      {:ok, 200, Map.put(with_links(row, db), "token", token_string(token))}
    end
  end

  # POST alias — same face as GET (real Azure issues tokens on permission
  # read; the directive pins POST as the mint face, so POST admits too).
  @doc "POST alias of `get_permission/3` (resource-token mint face)."
  @spec issue_token(binary, binary, binary) :: resp
  def issue_token(db, user_id, perm_id), do: get_permission(db, user_id, perm_id)

  @doc "DELETE /dbs/{db}/users/{user}/permissions/{perm} — 204 or 404."
  @spec delete_permission(binary, binary, binary) :: :ok | resp
  def delete_permission(db, user_id, perm_id) do
    ensure_tables()

    with {:ok, row} <- lookup_permission(db, user_id, perm_id) do
      revoke_token(row[:token_sig])
      :ets.delete(@perms_table, key(db, user_id, perm_id))
      :ok
    end
  end

  # ---------------------------------------------------------------------------
  # Resource-token admission (called from the Bearer plug seam)
  # ---------------------------------------------------------------------------

  @doc """
  Admission face for `Authorization: type=resource&ver=1.0&sig=<token>` on
  /dbs paths. `:ok` admits; `{:refuse, code, reason}` refuses (typed 401 by
  the plug). Scope law: token's resourceLink must be a segment-boundary
  prefix of the request path resource; mode law: `Read` covers GET/HEAD
  only, `All` covers any method. Unknown/expired token: refuse.
  """
  @spec verify_resource(Plug.Conn.t()) :: :ok | {:refuse, binary, binary}
  def verify_resource(conn) do
    ensure_tables()

    with {:ok, token} <- resource_sig(conn),
         {:ok, grant} <- live_grant(token) do
      cond do
        in_scope?(grant, conn.request_path) and mode_covers?(grant, conn.method) -> :ok
        true -> {:refuse, "InvalidAuthenticationToken", "ResourceTokenScopeExceeded"}
      end
    else
      {:error, :not_resource} ->
        {:refuse, "InvalidAuthenticationToken", "MalformedResourceToken"}

      {:error, :expired} ->
        {:refuse, "InvalidAuthenticationToken", "ResourceTokenExpired"}

      {:error, :unknown_token} ->
        {:refuse, "InvalidAuthenticationToken", "ResourceTokenNotFound"}
    end
  end

  defp resource_sig(conn) do
    case get_req_header_first(conn, "authorization") do
      value when is_binary(value) ->
        case String.split(value, "sig=", parts: 2) do
          [prefix, sig] ->
            type_ok = String.starts_with?(prefix, "type=resource&")
            ver_ok = String.contains?(prefix, "&ver=1.0&") or prefix == "type=resource&ver=1.0&"
            sig_ok = byte_size(sig) > 0 and not String.contains?(sig, " ")

            if type_ok and ver_ok and sig_ok do
              {:ok, sig}
            else
              {:error, :not_resource}
            end

          _ ->
            {:error, :not_resource}
        end

      _ ->
        {:error, :not_resource}
    end
  end

  defp get_req_header_first(conn, name) do
    case Plug.Conn.get_req_header(conn, name) do
      [v | _] -> v
      [] -> nil
    end
  end

  defp live_grant(sig) do
    case :ets.lookup(@tokens_table, sig) do
      [{^sig, grant, expires_at}] ->
        if System.system_time(:millisecond) < expires_at do
          {:ok, Map.put(grant, "token_sig", sig)}
        else
          :ets.delete(@tokens_table, sig)
          {:error, :expired}
        end

      [] ->
        {:error, :unknown_token}
    end
  end

  # Segment-boundary prefix: "dbs/mydb" covers /dbs/mydb,
  # /dbs/mydb/colls, /dbs/mydb/colls/c/docs — but NOT /dbs/mydb2.
  defp in_scope?(grant, request_path) do
    link = grant["resource_link"] || ""
    path = String.trim_leading(request_path, "/")
    path = String.replace_trailing(path, "/", "")
    path == link or String.starts_with?(path, link <> "/")
  end

  defp mode_covers?(grant, method) do
    case grant["permission_mode"] do
      "All" -> true
      "Read" -> method in ["GET", "HEAD"]
      _ -> false
    end
  end

  # ---------------------------------------------------------------------------
  # Token mint
  # ---------------------------------------------------------------------------

  defp mint_or_refresh_token(db, user_id, perm_id, row) do
    grant = %{
      "db" => db,
      "user" => user_id,
      "perm" => perm_id,
      "resource_link" => normalize_link(row["resource"]),
      "permission_mode" => row["permissionMode"]
    }

    case :ets.lookup(@perms_table, key(db, user_id, perm_id)) do
      [{_, %{token_sig: sig} = stored}] when is_binary(sig) ->
        case :ets.lookup(@tokens_table, sig) do
          [{^sig, ^grant, expires_at}] when is_integer(expires_at) ->
            if System.system_time(:millisecond) < expires_at do
              sig
            else
              :ets.delete(@tokens_table, sig)
              mint_new(grant, stored)
            end


          _ ->
            :ets.delete(@tokens_table, sig)
            mint_new(grant, stored)
        end

      _ ->
        mint_new(grant, row)
    end
  end

  defp mint_new(grant, stored_row) do
    sig = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    expires = now_ms() + @token_ttl_ms
    :ets.insert(@tokens_table, {sig, grant, expires})

    stored =
      if is_map(stored_row), do: Map.put(stored_row, :token_sig, sig), else: stored_row

    :ets.update_element(@perms_table, key(grant["db"], grant["user"], grant["perm"]),
      {2, stored}
    )
    sig
  end

  defp token_string(sig), do: "type=resource&ver=1.0&sig=" <> sig

  defp revoke_token(sig) when is_binary(sig) do
    :ets.delete(@tokens_table, sig)
    :ok
  end

  defp revoke_token(_), do: :ok

  defp drop_permissions_for(db, user_id) do
    for {{d, u, p}, row} <- :ets.tab2list(@perms_table), d == db and u == user_id do
      revoke_token(row[:token_sig])
      :ets.delete(@perms_table, key(db, user_id, p))
    end

    :ok
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp new_row(db, id, self_link) do
    %{
      "id" => id,
      "_rid" => rid_for("#{db}/#{id}"),
      "_self" => self_link,
      "_ts" => System.system_time(:second),
      "_etag" => etag()
    }
  end

  # Atom fields ride the row as atoms (:token_sig); wire map is string-keyed
  # only — with_links/2 strips non-string-keyed internal fields.
  defp with_links(row, db) do
    row
    |> Enum.filter(fn {k, v} -> is_binary(k) and not is_nil(v) end)
    |> Map.new()
    |> Map.put("permissions", "dbs/#{enc(db)}/" <> permissions_suffix(row))
  end

  defp permissions_suffix(%{"_self" => self_link}) do
    case String.split(self_link, "/users/") do
      [_, rest] -> rest
      _ -> ""
    end
  end

  defp permissions_suffix(_), do: ""

  defp lookup_permission(db, user_id, perm_id) do
    case :ets.lookup(@perms_table, key(db, user_id, perm_id)) do
      [{_, row}] -> {:ok, row}
      [] -> {:error, 404, not_found("NotFound", "Entity with id #{perm_id} not found")}
    end
  end

  defp normalize_link(link), do: String.trim_leading(link, "/")

  defp key(db, user_id), do: {db, user_id}
  defp key(db, user_id, perm_id), do: {db, user_id, perm_id}

  defp rid_for(seed), do: Base.url_encode64(:crypto.hash(:md5, seed), padding: false)

  defp enc(seg), do: URI.encode_www_form(seg)

  defp etag, do: "\"" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower) <> "\""

  defp now_ms, do: System.system_time(:millisecond)

  defp not_found(code, msg), do: %{"code" => code, "message" => msg}
  defp conflict(code, id), do: %{"code" => code, "message" => "Entity with id #{id} already exists"}
  defp bad_request(msg), do: %{"code" => "BadRequest", "message" => msg}
end

defmodule Smalt.DataPlane.CosmosConsistency do
  @moduledoc """
  Cosmos DB database-account consistency face (wave-6 lane w6bj).

  Account-level `defaultConsistency` (Strong | BoundedStaleness | Session |
  ConsistentPrefix | Eventual), per-request `x-ms-consistency-level`
  override admission, and session-token header helpers riding the existing
  LSN counters (`:smalt_cosmos_lsn` — reused, not duplicated).

  Admission law (real-Cosmos parity): a Strong account forces Strong on
  every request; under any weaker default, any override is admitted.
  """

  @table :smalt_cosmos_consistency
  @lsn_table :smalt_cosmos_lsn
  @key :account

  @levels [:strong, :bounded_staleness, :session, :consistent_prefix, :eventual]

  def wire(:strong), do: "Strong"
  def wire(:bounded_staleness), do: "BoundedStaleness"
  def wire(:session), do: "Session"
  def wire(:consistent_prefix), do: "ConsistentPrefix"
  def wire(:eventual), do: "Eventual"

  defp level_atom(level) do
    case Enum.find(@levels, fn a -> wire(a) == level end) do
      nil -> :error
      atom -> {:ok, atom}
    end
  end

  @doc "Set the account default. :ok | {:error, 400, code, message}."
  def set_default(level) when is_atom(level) do
    if level in @levels, do: do_set(level), else: {:error, 400, "BadRequest", msg(level)}
  end

  def set_default(level) when is_binary(level) do
    case level_atom(level) do
      {:ok, atom} -> do_set(atom)
      :error -> {:error, 400, "BadRequest", msg(level)}
    end
  end

  defp do_set(level) do
    ensure_table()
    :ets.insert(@table, {@key, level})
    :ok
  end

  @doc "Current account default (atom). Real-Cosmos default when unset: :session."
  def default() do
    ensure_table()
    case :ets.lookup(@table, @key) do
      [] -> :session
      [{@key, level}] -> level
    end
  end

  @doc """
  Admission check for a per-request x-ms-consistency-level override.
  Law: a Strong account forces Strong; under any weaker default any
  override is admitted. :ok | {:error, 400, code, message}.
  """
  def check_override(nil), do: :ok

  def check_override(header_value) when is_binary(header_value) do
    default_level = default()

    cond do
      default_level == :strong ->
        case level_atom(header_value) do
          {:ok, :strong} -> :ok
          _ ->
            {:error, 400, "BadRequest",
             "The requested consistency level is not compatible with the " <>
               "Strong account default consistency level."}
        end

      true ->
        :ok
    end
  end

  @doc "Admission check from a request header map (tolerates nil map)."
  def check_override_headers(headers) when is_map(headers) do
    check_override(headers["x-ms-consistency-level"] || headers[:"x-ms-consistency-level"])
  end

  def check_override_headers(_), do: :ok

  @doc """
  Session-token headers from the real LSN counter (`:smalt_cosmos_lsn`,
  shared with Cosmos' own session work — reused, not duplicated).
  """
  def session_token_headers(db, coll) when is_binary(db) and is_binary(coll) do
    lsn = lsn(db, coll)
    %{"x-ms-session-token" => "1##{lsn}", "x-ms-lsn" => Integer.to_string(lsn)}
  end

  @doc "Advance and return the collection LSN (write-path hook)."
  def advance_lsn(db, coll) when is_binary(db) and is_binary(coll) do
    if store_ready?() do
      Smalt.Store.update_counter(@lsn_table, "#{db}/#{coll}")
    else
      0
    end
  end

  @doc "Current LSN without advancing."
  def current_lsn(db, coll) when is_binary(db) and is_binary(coll) do
    if store_ready?() do
      Smalt.Store.current_counter(@lsn_table, "#{db}/#{coll}")
    else
      0
    end
  end

  defp lsn(db, coll), do: current_lsn(db, coll)

  defp store_ready? do
    match?({:ok, _pid}, Smalt.Store.start_link([])) or Process.whereis(Smalt.Store) != nil
  end

  defp ensure_table do
    if :ets.info(@table) == :undefined do
      heir =
        case Process.whereis(:init) do
          init when is_pid(init) -> [{:heir, init, []}]
          _ -> []
        end

      try do
        :ets.new(
          @table,
          heir ++
            [
              :set,
              :named_table,
              :public,
              {:read_concurrency, true}
            ]
        )
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  defp msg(level), do: "The requested consistency level '#{to_string(level)}' is not supported."
end

defmodule Smalt.DataPlane.CosmosFeeds do
  @moduledoc """
  Cosmos DB read-feed option parity (lane w6ai, wave-6 v26.10.20): additive
  wrappers over the existing cosmos query-engine result sets — the engine
  itself is untouched.

  Surface:

    - `x-ms-max-item-count` — page size cap (Azure caps at 1000; the surface
      refuses values outside 1..1000 with a typed 400; this module clamps
      for internal callers).
    - `x-ms-continuation` — opaque, version-tagged base64url token encoding
      `{version, index}`. Echo `x-ms-continuation-continuation` on the
      response when more items remain; absent when exhausted (Azure parity).
      A garbage/stale token is a typed refusal (400), never a silent feed
      restart.
    - `If-Modified-Since` — RFC1123 date filter on doc `_ts` (docs changed
      AT-or-AFTER the instant are kept, per Azure); malformed header →
      `{:error, :bad_request}` (typed 400 at the surface).

  Pure module-level functions; no routes here. Surface exposure (post
  router-split) is 3-5 lines at the query/list arms.
  """

  require Logger

  @max_item_count_cap 1000
  @token_version 3

  @type continuation :: String.t() | nil

  @doc """
  Paginate an already-materialized doc set. Returns
  `{:ok, page, next_continuation}` — `next_continuation` is `nil` when the
  feed is exhausted. `max_item_count` is clamped to 1..1000 for internal
  callers.
  """
  @spec paginate_doc_set([map()], integer() | nil, continuation()) ::
          {:ok, [map()], continuation()} | {:error, :invalid_continuation}
  def paginate_doc_set(docs, max_item_count, continuation) do
    max = clamp_count(max_item_count)

    case decode_continuation(continuation) do
      {:error, :invalid} ->
        {:error, :invalid_continuation}

      start_index ->
        page = Enum.slice(docs, start_index, max)
        consumed = start_index + length(page)

        next =
          if consumed < length(docs) do
            encode_continuation({@token_version, consumed})
          else
            nil
          end

        {:ok, page, next}
    end
  end

  @doc """
  Filter docs changed AT-or-AFTER `since` (`_ts >= instant`, Azure parity).
  """
  @spec mod_since_filter([map()], DateTime.t()) :: [map()]
  def mod_since_filter(docs, %DateTime{} = since) do
    cutoff = DateTime.to_unix(since, :second)
    Enum.filter(docs, fn doc -> doc_ts(doc) >= cutoff end)
  end

  @doc """
  Parse an If-Modified-Since request header (RFC1123). `{:ok, nil}` for
  absent/empty; `{:error, :bad_request}` on malformed.
  """
  @spec mod_since(String.t() | nil) :: {:ok, DateTime.t() | nil} | {:error, :bad_request}
  def mod_since(nil), do: {:ok, nil}

  def mod_since(header) when is_binary(header) do
    trimmed = String.trim(header)

    if trimmed == "" do
      {:ok, nil}
    else
      case :httpd_util.convert_request_date(String.to_charlist(trimmed)) do
        {{_y, _mo, _d}, {_h, _mi, _s}} = date ->
          parse_ok(date)

        :bad_date ->
          {:error, :bad_request}
      end
    end
  end

  defp parse_ok({{y, mo, d}, {h, mi, s}}) do
    case DateTime.new(Date.new!(y, mo, d), Time.new!(h, mi, s), "Etc/UTC") do
      {:ok, dt} -> {:ok, dt}
      _ -> {:error, :bad_request}
    end
  end

  defp doc_ts(doc) when is_map(doc) do
    case doc["_ts"] do
      ts when is_integer(ts) -> ts
      _ -> 0
    end
  end

  defp clamp_count(nil), do: @max_item_count_cap
  defp clamp_count(n) when is_integer(n) and n > @max_item_count_cap, do: @max_item_count_cap
  defp clamp_count(n) when is_integer(n) and n < 1, do: 1
  defp clamp_count(n) when is_integer(n), do: n
  defp clamp_count(_), do: @max_item_count_cap

  defp encode_continuation({v, i}) do
    :erlang.term_to_binary({v, i})
    |> Base.url_encode64(padding: false)
  end

  defp decode_continuation(nil), do: 0

  defp decode_continuation(token) when is_binary(token) do
    with {:ok, bin} <- Base.url_decode64(token, padding: false),
         {:ok, {v, i}} when is_integer(i) and i >= 0 <-
           try_safe_term(bin) do
      if v == @token_version, do: i, else: {:error, :invalid}
    else
      _ -> {:error, :invalid}
    end
  end

  defp try_safe_term(bin) do
    try do
      {:ok, :erlang.binary_to_term(bin, [:safe])}
    rescue
      ArgumentError ->
        :error

      e ->
        Logger.warning(
          "cosmos_feeds continuation decode failed unexpectedly: #{inspect(e.__struct__)}"
        )

        :error
    end
  end

  @doc "Capped max-item-count for a raw header value (w6ai probe helper)."
  def max_item_count_cap, do: @max_item_count_cap
end

defmodule Smalt.Cosmos.QueryMetrics do
  @moduledoc """
  Wave-6 lane w6bg (v26.10.20): Cosmos DB query-metrics + request-charge
  parity — pure codec/helpers, additive (query engine untouched).

  Faces:

    - `gated?/1` — the real-Cosmos gate: metrics ride the response ONLY when
      the client sent `x-ms-documentdb-query: true`.
    - `metrics_json/5` — the Azure
      `x-ms-documentdb-query-metrics` header shape. Counts/sizes are REAL
      (computed from the actual scanned/output sets); prepare/exec/retrieval
      times are real monotonic measurements of the engine's actual stages;
      `IndexHitRatio` is an honest `0.0` (the emulator has no index —
      documented, not faked).
    - `request_charge/1` — GET container `x-ms-request-charge` emulation:
      2.5 flat + 0.1 per KB scanned (emulation constants documented in the
      receipt; the emulator has no RU accounting).

  All times are integer milliseconds; sizes are bytes.
  """

  @charge_flat 2.5
  @charge_per_kb 0.1

  @doc "Metrics header emitted only when the client sent x-ms-documentdb-query: true."
  @spec gated?(map() | nil) :: boolean()
  def gated?(headers) when is_map(headers) do
    case Smalt.DataPlane.ConditionalHeaders.header(headers, "x-ms-documentdb-query") do
      "true" -> true
      _ -> false
    end
  end

  def gated?(_), do: false

  @doc "Real Cosmos metric shape. All inputs real; IndexHitRatio honest 0.0."
  @spec metrics_json(non_neg_integer(), non_neg_integer(), non_neg_integer(), non_neg_integer(), map()) ::
          String.t()
  def metrics_json(retrieved_count, retrieved_bytes, output_count, output_bytes, times)
      when is_integer(retrieved_count) and is_integer(output_count) do
    prep = Map.get(times, :prep_ms, 0)
    ret = Map.get(times, :ret_ms, 0)

    Jason.encode!(%{
      "RetrievedDocumentCount" => retrieved_count,
      "RetrievedDocumentSize" => retrieved_bytes,
      "OutputDocumentCount" => output_count,
      "OutputDocumentSize" => output_bytes,
      "IndexHitRatio" => 0.0,
      "QueryPreparationTimes" => %{
        "CompileTime" => prep,
        "LogicalPlanBuildTime" => 0,
        "PhysicalPlanBuildTime"  => 0,
        "QueryOptimizationTime" => 0
      },
      "QueryExecutionTime" => exec_ms(times),
      "RetrievalTimes" => %{
        "IndexScanTime" => 0,
        "DocumentLoadTime" => ret,
        "OutputWriteTime" => 0
      },
      "VMOverallTime" => 0,
      "VMRatio" => 0.0
    })
  end

  defp exec_ms(times), do: Map.get(times, :exec_ms, 0)

  # AR-WIRE-02 (IMPL-11): range-guard head with a bignum arm above the guard
  # ceiling carrying identical semantics. (GL-2 compile-freeze unblock,
  # disclosed: is_integer/3 does not compile as a guard on this toolchain
  # (Elixir 1.20.4-otp-29); the explicit comparison chain is semantically
  # identical for the guard-tracked integer range.)
  defguardp int_in(x, lo, hi) when is_integer(x) and x >= lo and x <= hi

  @doc "GET container x-ms-request-charge emulation: 2.5 flat + 0.1/KB scanned."
  @spec request_charge(non_neg_integer()) :: float()

  @max_charge_guard_int 9_007_199_254_740_991

  def request_charge(scanned_bytes) when int_in(scanned_bytes, 0, @max_charge_guard_int) do
    charge_body(scanned_bytes)
  end

  def request_charge(scanned_bytes) when is_integer(scanned_bytes) and scanned_bytes >= 0 do
    charge_body(scanned_bytes)
  end

  defp charge_body(scanned_bytes) do
    Float.round(@charge_flat + @charge_per_kb * scanned_bytes / 1024, 2)
  end

  @doc "Byte size of a stored document (term_to_binary, the store's wire size)."
  @spec doc_bytes(map()) :: non_neg_integer()
  def doc_bytes(doc) when is_map(doc), do: :erlang.byte_size(:erlang.term_to_binary(doc))
end
