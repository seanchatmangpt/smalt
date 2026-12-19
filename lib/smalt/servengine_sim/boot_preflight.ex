defmodule Smalt.ServengineSim.FeBundleProbe do
  @moduledoc """
  Scans built Vite JS/HTML bundle assets for broken endpoint / env-wiring
  regressions before serving or packaging:

    * `https://auth/token` (empty host interpolated into `https://${host}/auth/token`)
    * `//auth/token` (protocol-relative fallback from empty auth base URL)
    * `localhost:4000` / `127.0.0.1:4000` / `[::1]:4000` (hardcoded loopback
      dev backend URL leaked into build output; host match is case-insensitive)
    * unset `VITE_PLATFORM_RPC_BASE_URL` (unreplaced `import.meta.env`,
      template placeholder, or empty/`null`/`undefined`/`void 0` binding)
    * unset `VITE_PLATFORM_AUTH_URL` (same)

  Returns `{:ok, report}` when clean and `{:refused, report}` when any finding
  is observed. Missing/unreadable targets or directories with no JS/HTML assets
  return `{:error, reason}` rather than passing vacuously.
  """

  @asset_extensions ~w(.js .mjs .cjs .html .htm)

  @type finding_kind ::
          :https_auth_token
          | :protocol_relative_auth_token
          | :localhost_4000
          | :unset_vite_platform_rpc_base_url
          | :unset_vite_platform_auth_url

  @type finding :: %{
          kind: finding_kind(),
          pattern: String.t(),
          file: String.t(),
          line: pos_integer(),
          column: pos_integer(),
          match: String.t(),
          snippet: String.t()
        }

  @type report :: %{
          status: :ok | :refused,
          root: String.t() | nil,
          files_scanned: [String.t()],
          file_count: non_neg_integer(),
          findings: [finding()],
          counts: %{optional(finding_kind()) => non_neg_integer()}
        }

  @https_auth_token_re ~r/https:\/\/auth\/token/
  # Avoid double-counting `https://auth/token` as `//auth/token`, while still
  # catching `"//auth/token"`, `'//auth/token'`, and `https://host//auth/token`.
  @protocol_relative_auth_token_re ~r/(?<![A-Za-z0-9+.-]:)\/\/auth\/token/
  # Phoenix/Vite default loopback backends. `(?![0-9])` keeps `*:40000` clean.
  # `(?i)` covers `Localhost` / `LOCALHOST` host casing in bundled assets.
  @localhost_4000_re ~r/(?i)(?:localhost|127\.0\.0\.1|\[::1\]):4000(?![0-9])/

  unset_env_regex = fn var_name ->
    v = Regex.escape(var_name)

    [
      ~S/(?:import\.meta|process)\.env(?:\?\.|\.)<<VAR>>\b/,
      ~S/(?:import\.meta|process)\.env(?:\?\.)?\[\s*["']<<VAR>>["']\s*\]/,
      ~S/%<<VAR>>%/,
      ~S/\$\{<<VAR>>\}/,
      ~S/\{\{\s*<<VAR>>\s*\}\}/,
      ~S/__<<VAR>>__/,
      ~S/["']?<<VAR>>["']?\s*(?::|=)\s*(?:"\s*"|'\s*'|`\s*`|null\b|undefined\b|void\s+0\b|void\s*\(\s*0\s*\)|"undefined"|'undefined'|"null"|'null')/,
      ~S/<meta\b[^>]*\bname=["']<<VAR>>["'][^>]*\bcontent=["']\s*["'][^>]*>/,
      ~S/<meta\b[^>]*\bcontent=["']\s*["'][^>]*\bname=["']<<VAR>>["'][^>]*>/
    ]
    |> Enum.map(&String.replace(&1, "<<VAR>>", v))
    |> Enum.join("|")
    |> Regex.compile!()
  end

  @rules [
    {:https_auth_token, "https://auth/token", @https_auth_token_re},
    {:protocol_relative_auth_token, "//auth/token", @protocol_relative_auth_token_re},
    {:localhost_4000, "loopback:4000", @localhost_4000_re},
    {:unset_vite_platform_rpc_base_url, "unset VITE_PLATFORM_RPC_BASE_URL",
     unset_env_regex.("VITE_PLATFORM_RPC_BASE_URL")},
    {:unset_vite_platform_auth_url, "unset VITE_PLATFORM_AUTH_URL",
     unset_env_regex.("VITE_PLATFORM_AUTH_URL")}
  ]

  @env_checks [
    {"VITE_PLATFORM_RPC_BASE_URL", :unset_vite_platform_rpc_base_url,
     "unset VITE_PLATFORM_RPC_BASE_URL"},
    {"VITE_PLATFORM_AUTH_URL", :unset_vite_platform_auth_url, "unset VITE_PLATFORM_AUTH_URL"}
  ]

  @doc "All finding kinds emitted by this probe."
  @spec finding_kinds() :: [finding_kind()]
  def finding_kinds do
    Enum.map(@rules, &elem(&1, 0))
  end

  @doc "Returns true when `path` is a built Vite JS or HTML asset."
  @spec vite_asset?(Path.t()) :: boolean()
  def vite_asset?(path) when is_binary(path) do
    String.downcase(Path.extname(path)) in @asset_extensions
  end

  @doc """
  Recursively scans built Vite JS/HTML files under `dir`.

  Options:
    * `:allow_empty` - when `true`, an asset-less directory returns `{:ok, report}`
      instead of `{:error, :no_assets}` (default `false`).
    * `:env` - optional map of build/runtime environment variables to also check
      for missing or blank `VITE_PLATFORM_RPC_BASE_URL` and `VITE_PLATFORM_AUTH_URL`.
  """
  @spec scan_dir(Path.t(), keyword()) :: {:ok, report()} | {:refused, report()} | {:error, atom()}
  def scan_dir(dir, opts \\ []) when is_binary(dir) do
    cond do
      not File.exists?(dir) ->
        {:error, :enoent}

      not File.dir?(dir) ->
        {:error, :not_a_directory}

      true ->
        files = collect_assets(dir)

        if files == [] and not Keyword.get(opts, :allow_empty, false) do
          {:error, :no_assets}
        else
          file_findings =
            Enum.flat_map(files, fn path ->
              rel = Path.relative_to(path, dir)
              content = File.read!(path)
              find_in_content(content, rel)
            end)

          findings = file_findings ++ env_findings(Keyword.get(opts, :env))

          dir
          |> build_report(Enum.map(files, &Path.relative_to(&1, dir)), findings)
          |> report_tuple()
        end
    end
  end

  @doc "Scans a single built Vite JS/HTML file."
  @spec scan_file(Path.t(), keyword()) ::
          {:ok, report()} | {:refused, report()} | {:error, atom()}
  def scan_file(path, opts \\ []) when is_binary(path) do
    case File.read(path) do
      {:ok, content} ->
        findings = find_in_content(content, path) ++ env_findings(Keyword.get(opts, :env))
        build_report(Path.dirname(path), [path], findings) |> report_tuple()

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Scans in-memory JS or HTML asset content."
  @spec scan_content(binary(), keyword()) :: {:ok, report()} | {:refused, report()}
  def scan_content(content, opts \\ []) when is_binary(content) do
    file = Keyword.get(opts, :file, "<memory>")
    findings = find_in_content(content, file) ++ env_findings(Keyword.get(opts, :env))
    build_report(nil, [file], findings) |> report_tuple()
  end

  @doc "Formats a human-readable summary of a probe report."
  @spec format_report(report()) :: String.t()
  def format_report(%{status: :ok, file_count: count}) do
    "FE_BUNDLE_PROBE OK: #{count} asset(s) scanned, 0 findings"
  end

  def format_report(%{status: :refused, file_count: count, findings: findings}) do
    lines =
      Enum.map(findings, fn f ->
        "  - [#{f.kind}] #{f.file}:#{f.line}:#{f.column} matched #{inspect(f.match)} (#{f.snippet})"
      end)

    Enum.join(
      [
        "FE_BUNDLE_PROBE REFUSED: #{length(findings)} finding(s) across #{count} asset(s)"
        | lines
      ],
      "\n"
    )
  end

  # -- internals ---------------------------------------------------------------

  defp collect_assets(dir) do
    dir
    |> walk_files()
    |> Enum.filter(&vite_asset?/1)
    |> Enum.sort()
  end

  defp walk_files(dir) do
    case File.ls(dir) do
      {:ok, entries} ->
        Enum.flat_map(entries, fn entry ->
          full = Path.join(dir, entry)

          cond do
            File.dir?(full) -> walk_files(full)
            File.regular?(full) -> [full]
            true -> []
          end
        end)

      {:error, _} ->
        []
    end
  end

  defp find_in_content(content, file) do
    @rules
    |> Enum.flat_map(fn {kind, pattern_label, regex} ->
      Regex.scan(regex, content, return: :index)
      |> Enum.map(fn [{offset, len} | _] ->
        {line, column} = line_col(content, offset)

        %{
          kind: kind,
          pattern: pattern_label,
          file: file,
          line: line,
          column: column,
          match: binary_part(content, offset, len),
          snippet: bounded_snippet(content, offset, len)
        }
      end)
    end)
    |> Enum.sort_by(&{&1.line, &1.column, &1.kind})
  end

  defp env_findings(nil), do: []

  defp env_findings(env) when is_map(env) do
    Enum.flat_map(@env_checks, fn {var_name, kind, pattern_label} ->
      val = Map.get(env, var_name)

      if is_binary(val) and String.trim(val) != "" do
        []
      else
        [
          %{
            kind: kind,
            pattern: pattern_label,
            file: "<env>",
            line: 1,
            column: 1,
            match: "#{var_name}=#{inspect(val)}",
            snippet: "#{var_name} is unset or empty"
          }
        ]
      end
    end)
  end

  defp line_col(content, offset) do
    prefix = binary_part(content, 0, offset)
    lines = :binary.matches(prefix, "\n")
    line = length(lines) + 1

    col =
      case List.last(lines) do
        nil -> offset + 1
        {nl_pos, 1} -> offset - nl_pos
      end

    {line, col}
  end

  defp bounded_snippet(content, offset, len) do
    total = byte_size(content)
    start_pos = max(0, offset - 32)
    end_pos = min(total, offset + len + 32)

    content
    |> binary_part(start_pos, end_pos - start_pos)
    |> valid_utf8_slice()
    |> String.replace(~r/[\r\n\t]+/, " ")
  end

  defp valid_utf8_slice(bin) do
    bin
    |> String.chunk(:valid)
    |> Enum.filter(&String.valid?/1)
    |> Enum.join()
  end

  defp build_report(root, files_scanned, findings) do
    counts =
      Enum.reduce(findings, %{}, fn %{kind: kind}, acc ->
        Map.update(acc, kind, 1, &(&1 + 1))
      end)

    %{
      status: if(findings == [], do: :ok, else: :refused),
      root: root,
      files_scanned: files_scanned,
      file_count: length(files_scanned),
      findings: findings,
      counts: counts
    }
  end

  defp report_tuple(%{status: :ok} = report), do: {:ok, report}
  defp report_tuple(%{status: :refused} = report), do: {:refused, report}
end

defmodule Smalt.ServengineSim.ContainerFsPreflight do
  @moduledoc """
  Simulates non-root `USER nobody` container boot preflight checks for `xaas` /
  ServEngine deployments.

  Models the Cloud Run / Docker release failure classes documented in
  `GAP-SIM-A2A-FILESTORE`, `GAP-SIM-RUNTIME-EKV-CLUSTER`, and
  `GAP-SIM-RUNTIME-PROD-SECRETS`:

    1. Non-root runtime identity (`USER nobody`, uid `65534`, unwritable
       `HOME=/nonexistent`).
    2. `XAAS_A2A_DATA_DIR` must be explicitly configured, canonicalized under
       `/app`, writable by `nobody`, and never `/var/lib/xaas` (or any subpath
       under `/var/lib/xaas`).
    3. `XAAS_PPLAN_DETS_PATH` must be explicitly configured (no silent fallback
       to `~/.xaas/pplan_durable_store`), canonicalized under `/app`, writable
       by `nobody`, and never under `/var/lib/xaas`.
    4. `ash_a2a` EKV quorum requires `cluster_size >= 3` on
       `:receipt_store_ekv_opts` (and on `:authority_broker` EKV opts when
       configured).

  When `:sandbox_root` is passed, container paths under `/` are mapped into
  the temporary directory on disk and verified with real directory creation and
  write/remove probes; otherwise the check evaluates against the simulated
  `USER nobody` container filesystem policy.
  """

  @app_root "/app"
  @refused_root "/var/lib/xaas"
  @min_cluster_size 3
  @nobody_uid 65_534
  @nobody_gid 65_534

  @type violation ::
          {:root_user_forbidden, map()}
          | {:missing_env, String.t()}
          | {:relative_path, String.t(), String.t()}
          | {:refused_var_lib_xaas, String.t(), String.t()}
          | {:outside_app_root, String.t(), String.t()}
          | {:not_writable, String.t(), String.t(), term()}
          | {:path_collision, String.t()}
          | {:insufficient_cluster_size, :receipt_store | :authority_broker, integer()}
          | {:invalid_cluster_size, :receipt_store | :authority_broker, term()}

  @type report :: %{
          status: :ok,
          user: map(),
          xaas_a2a_data_dir: String.t(),
          xaas_pplan_dets_path: String.t(),
          cluster_size: pos_integer(),
          authority_broker_cluster_size: pos_integer() | nil,
          probed_on_disk?: boolean()
        }

  defmodule Error do
    @moduledoc "Raised by `Smalt.ServengineSim.ContainerFsPreflight.check!/1` on preflight refusal."
    defexception [:violations]

    @impl true
    def message(%__MODULE__{violations: violations}) do
      formatted = Enum.map_join(violations, "; ", &inspect/1)
      "container fs preflight refused boot: [#{formatted}]"
    end
  end

  @doc """
  Default `USER nobody` container filesystem specification.
  """
  @spec default_container_spec() :: map()
  def default_container_spec do
    %{
      user: %{name: "nobody", uid: @nobody_uid, gid: @nobody_gid, home: "/nonexistent"},
      app_root: @app_root,
      refused_roots: [@refused_root],
      min_cluster_size: @min_cluster_size,
      writable_roots: [@app_root]
    }
  end

  @doc """
  Runs all simulated `USER nobody` container boot preflight checks.

  Returns `{:ok, report}` when every check passes, or `{:error, violations}`
  listing every failed check.

  ## Options

    * `:env` - Map of environment variables (e.g. `%{"XAAS_A2A_DATA_DIR" => ...}`).
      Unset keys fall back to `System.get_env/1`.
    * `:user` - Simulated user (`"nobody"`, `"root"`, or a map with `:name` / `:uid`).
      Defaults to `%{name: "nobody", uid: 65534, gid: 65534, home: "/nonexistent"}`.
    * `:ash_a2a` - Keyword list or map mirroring `config :ash_a2a`
      (`:receipt_store_ekv_opts`, `:authority_broker`, `:authority_broker_ekv_opts`,
      or `:cluster_size`).
    * `:writable_roots` - List of container paths writable by `:user` in virtual mode.
      Defaults to `["/app"]`.
    * `:readonly_paths` - List of container paths (subtrees) explicitly marked
      read-only / unwritable in virtual mode. Defaults to `[]`.
    * `:sandbox_root` - Optional host directory mapped as container `/`. When set,
      writable paths are probed on disk via `File.mkdir_p/1` and file write/delete.
  """
  @spec check(keyword() | map()) :: {:ok, report()} | {:error, [violation()]}
  def check(opts \\ []) do
    opts = Map.new(opts)
    user = normalize_user(Map.get(opts, :user, default_container_spec().user))
    env = Map.get(opts, :env, %{})
    ash_a2a = Map.get(opts, :ash_a2a, [])
    sandbox_root = Map.get(opts, :sandbox_root)
    writable_roots = Map.get(opts, :writable_roots, [@app_root])
    readonly_paths = Map.get(opts, :readonly_paths, [])

    fs_ctx = %{
      user: user,
      sandbox_root: sandbox_root,
      writable_roots: Enum.map(writable_roots, &Path.expand/1),
      readonly_paths: Enum.map(readonly_paths, &Path.expand/1)
    }

    user_violations = check_user(user)

    {a2a_path, a2a_violations} =
      check_container_path("XAAS_A2A_DATA_DIR", fetch_env(env, "XAAS_A2A_DATA_DIR"), :dir, fs_ctx)

    {pplan_path, pplan_violations} =
      check_container_path(
        "XAAS_PPLAN_DETS_PATH",
        fetch_env(env, "XAAS_PPLAN_DETS_PATH"),
        :path,
        fs_ctx
      )

    collision_violations = check_path_collision(a2a_path, pplan_path)
    {receipt_cs, broker_cs, cluster_violations} = check_cluster_sizes(ash_a2a, env)

    violations =
      user_violations ++
        a2a_violations ++
        pplan_violations ++
        collision_violations ++
        cluster_violations

    if violations == [] do
      {:ok,
       %{
         status: :ok,
         user: user,
         xaas_a2a_data_dir: a2a_path,
         xaas_pplan_dets_path: pplan_path,
         cluster_size: receipt_cs,
         authority_broker_cluster_size: broker_cs,
         probed_on_disk?: not is_nil(sandbox_root)
       }}
    else
      {:error, violations}
    end
  end

  @doc """
  Same as `check/1`, returning the report on `:ok` or raising
  `Smalt.ServengineSim.ContainerFsPreflight.Error` on refusal.
  """
  @spec check!(keyword() | map()) :: report()
  def check!(opts \\ []) do
    case check(opts) do
      {:ok, report} -> report
      {:error, violations} -> raise Error, violations: violations
    end
  end

  @doc """
  True when `path` resolves to `root` or a descendant of `root` after lexical
  normalization (`Path.expand/1`).
  """
  @spec under_dir?(String.t(), String.t()) :: boolean()
  def under_dir?(path, root) when is_binary(path) and is_binary(root) do
    expanded_path = Path.expand(path)
    expanded_root = Path.expand(root)

    expanded_path == expanded_root or
      String.starts_with?(expanded_path, String.trim_trailing(expanded_root, "/") <> "/")
  end

  # --- User check ---

  defp normalize_user(name) when is_binary(name) do
    if name == "root" do
      %{name: "root", uid: 0, gid: 0, home: "/root"}
    else
      %{name: name, uid: @nobody_uid, gid: @nobody_gid, home: "/nonexistent"}
    end
  end

  defp normalize_user(user) when is_map(user) do
    %{
      name: Map.get(user, :name, "nobody"),
      uid: Map.get(user, :uid, @nobody_uid),
      gid: Map.get(user, :gid, @nobody_gid),
      home: Map.get(user, :home, "/nonexistent")
    }
  end

  defp check_user(%{name: "root"} = user), do: [{:root_user_forbidden, user}]
  defp check_user(%{uid: 0} = user), do: [{:root_user_forbidden, user}]
  defp check_user(_user), do: []

  # --- Path & writable checks ---

  defp fetch_env(env, key) when is_map(env) do
    case Map.fetch(env, key) do
      {:ok, val} -> val
      :error -> System.get_env(key)
    end
  end

  defp check_container_path(env_name, nil, _kind, _fs_ctx),
    do: {nil, [{:missing_env, env_name}]}

  defp check_container_path(env_name, raw, kind, fs_ctx) when is_binary(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed == "" ->
        {nil, [{:missing_env, env_name}]}

      not String.starts_with?(trimmed, "/") ->
        {nil, [{:relative_path, env_name, trimmed}]}

      true ->
        expanded = Path.expand(trimmed)

        cond do
          under_dir?(expanded, @refused_root) ->
            {expanded, [{:refused_var_lib_xaas, env_name, expanded}]}

          not under_dir?(expanded, @app_root) ->
            {expanded, [{:outside_app_root, env_name, expanded}]}

          true ->
            case verify_writable(expanded, kind, fs_ctx) do
              :ok -> {expanded, []}
              {:error, reason} -> {expanded, [{:not_writable, env_name, expanded, reason}]}
            end
        end
    end
  end

  defp check_container_path(env_name, other, _kind, _fs_ctx),
    do: {nil, [{:relative_path, env_name, inspect(other)}]}

  defp verify_writable(expanded, kind, %{sandbox_root: nil} = fs_ctx) do
    cond do
      Enum.any?(fs_ctx.readonly_paths, &under_dir?(expanded, &1)) ->
        {:error, :eacces}

      Enum.any?(fs_ctx.writable_roots, &under_dir?(expanded, &1)) ->
        :ok

      true ->
        {:error, {:unwritable_by_user, fs_ctx.user.name, kind}}
    end
  end

  defp verify_writable(expanded, kind, %{sandbox_root: sandbox_root} = fs_ctx)
       when is_binary(sandbox_root) do
    cond do
      Enum.any?(fs_ctx.readonly_paths, &under_dir?(expanded, &1)) ->
        {:error, :eacces}

      not Enum.any?(fs_ctx.writable_roots, &under_dir?(expanded, &1)) ->
        {:error, {:unwritable_by_user, fs_ctx.user.name, kind}}

      true ->
        probe_sandbox_path(expanded, kind, sandbox_root)
    end
  end

  defp probe_sandbox_path(container_path, kind, sandbox_root) do
    rel = String.trim_leading(container_path, "/")
    host_path = Path.join(sandbox_root, rel)

    target_dir =
      case kind do
        :dir -> host_path
        :path -> Path.dirname(host_path)
      end

    with :ok <- ensure_dir_writable(target_dir),
         :ok <- write_and_remove_probe(target_dir) do
      :ok
    end
  end

  defp ensure_dir_writable(dir) do
    case File.mkdir_p(dir) do
      :ok -> check_stat_writable(dir)
      {:error, reason} -> {:error, reason}
    end
  end

  defp check_stat_writable(dir) do
    case File.stat(dir) do
      {:ok, %File.Stat{access: access}} when access in [:read_write, :write] -> :ok
      {:ok, %File.Stat{}} -> {:error, :eacces}
      {:error, reason} -> {:error, reason}
    end
  end

  defp write_and_remove_probe(dir) do
    probe = Path.join(dir, ".preflight_probe_#{System.unique_integer([:positive])}")

    case File.write(probe, "ok") do
      :ok ->
        _ = File.rm(probe)
        :ok

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp check_path_collision(a2a, pplan) when is_binary(a2a) and is_binary(pplan) do
    if a2a == pplan do
      [{:path_collision, a2a}]
    else
      []
    end
  end

  defp check_path_collision(_a2a, _pplan), do: []

  # --- ash_a2a cluster_size >= 3 checks ---

  defp check_cluster_sizes(ash_a2a, env) do
    ash_map = to_map(ash_a2a)
    ekv_opts = to_map(Map.get(ash_map, :receipt_store_ekv_opts, []))

    raw_receipt_cs =
      Map.get(
        ekv_opts,
        :cluster_size,
        Map.get(ash_map, :cluster_size, parse_env_cluster_size(env))
      )

    {receipt_cs, receipt_violations} = validate_cluster_size(:receipt_store, raw_receipt_cs)

    {broker_cs, broker_violations} =
      case extract_broker_cluster_size(ash_map) do
        :not_configured -> {nil, []}
        {:ok, raw_broker_cs} -> validate_cluster_size(:authority_broker, raw_broker_cs)
      end

    {receipt_cs, broker_cs, receipt_violations ++ broker_violations}
  end

  defp extract_broker_cluster_size(ash_map) do
    cond do
      Map.has_key?(ash_map, :authority_broker_ekv_opts) ->
        opts = to_map(Map.get(ash_map, :authority_broker_ekv_opts))
        {:ok, Map.get(opts, :cluster_size, 1)}

      match?({_mod, opts} when is_list(opts) or is_map(opts), Map.get(ash_map, :authority_broker)) ->
        {_mod, opts} = Map.get(ash_map, :authority_broker)
        {:ok, Map.get(to_map(opts), :cluster_size, 1)}

      true ->
        :not_configured
    end
  end

  defp parse_env_cluster_size(env) do
    case fetch_env(env, "ASH_A2A_EKV_CLUSTER_SIZE") do
      nil ->
        1

      "" ->
        1

      val when is_binary(val) ->
        case Integer.parse(String.trim(val)) do
          {n, ""} -> n
          _ -> val
        end

      other ->
        other
    end
  end

  defp validate_cluster_size(_component, n) when is_integer(n) and n >= @min_cluster_size,
    do: {n, []}

  defp validate_cluster_size(component, n) when is_integer(n),
    do: {n, [{:insufficient_cluster_size, component, n}]}

  defp validate_cluster_size(component, invalid),
    do: {nil, [{:invalid_cluster_size, component, invalid}]}

  defp to_map(val) when is_map(val), do: val
  defp to_map(val) when is_list(val), do: Map.new(val)
  defp to_map(_), do: %{}
end

defmodule Smalt.ServengineSim.ProdEnvContract do
  @moduledoc """
  Validates the full `xaas` `:prod` environment and secret contract before boot.

  Models the fail-closed `:prod` runtime requirements across `xaas/config/runtime.exs`,
  `xaas/lib/xaas/vault.ex`, `xaas/lib/xaas/secrets.ex`, `xaas/lib/xaas_web/router.ex`,
  `xaas/lib/xaas/serv_engine/prod_bootstrap.ex`, and
  `xaas/lib/xaas/serv_engine/commercial/changes/payment_method_sensitive_fields.ex`:

    * `DATABASE_URL` — valid `ecto`/`postgres`/`postgresql` URI with credentials,
      explicit host, non-empty database name, no Cloud SQL `?host=/cloudsql/...`
      query parameter (`GAP-SIM-RUNTIME-DB-URL`), and valid optional `socket_dir`.
    * `SECRET_KEY_BASE` — >= 64 bytes, refusing committed dev/test/placeholder values.
    * `CLOAK_KEY` — valid base64 decoding to 32 raw bytes (AES-256-GCM), refusing
      the committed dev placeholder in `Xaas.Vault`.
    * `BLIND_INDEX_KEY` — valid base64 decoding to >= 32 raw bytes, and distinct
      in raw bytes from `CLOAK_KEY` (HMAC-SHA256 pepper separation).
    * `USER_SOCKET_SALT` — >= 16 bytes, refusing committed endpoint/config salts.
    * `TOKEN_SIGNING_SECRET` — >= 32 bytes (JWT signing floor), refusing
      committed dev/test literals.
    * `A2A_BASE_URL` — `https://` URL with non-loopback host, non-root path, no
      trailing `/`, and no query/fragment (matches `router.ex` `<> "/..."` mounts).
    * `XAAS_A2A_*_KEY` (`XAAS_A2A_OUTBOX_KEY`, `XAAS_A2A_BINDING_KEY`,
      `XAAS_A2A_CLAIM_STORE_KEY`, plus any extra `XAAS_A2A_*_KEY` present) —
      valid base64 decoding to >= 32 raw bytes, refusing committed dev literals.
    * `ADMIN_PASSWORD` — non-blank, >= 8 trimmed bytes (matching
      `Xaas.ServEngine.ProdBootstrap`), refusing placeholders and weak defaults.

  Optionally (when `include_runtime_extras: true` or when present in `env`),
  also validates `ONETIME_REVOKE_KEY`, `INTERNAL_API_TOKEN`, `XAAS_A2A_DATA_DIR`,
  and `CORS_ORIGINS`.

  Findings never echo raw secret values so reports and exceptions are safe to log.
  """

  @core_vars [
    "DATABASE_URL",
    "SECRET_KEY_BASE",
    "CLOAK_KEY",
    "BLIND_INDEX_KEY",
    "USER_SOCKET_SALT",
    "TOKEN_SIGNING_SECRET",
    "A2A_BASE_URL",
    "XAAS_A2A_OUTBOX_KEY",
    "XAAS_A2A_BINDING_KEY",
    "XAAS_A2A_CLAIM_STORE_KEY",
    "ADMIN_PASSWORD"
  ]

  @a2a_key_vars [
    "XAAS_A2A_OUTBOX_KEY",
    "XAAS_A2A_BINDING_KEY",
    "XAAS_A2A_CLAIM_STORE_KEY"
  ]

  @runtime_extra_vars [
    "ONETIME_REVOKE_KEY",
    "INTERNAL_API_TOKEN",
    "XAAS_A2A_DATA_DIR",
    "CORS_ORIGINS"
  ]

  @a2a_key_pattern ~r/^XAAS_A2A_[A-Z0-9_]+_KEY$/

  # Committed dev/test literals in xaas that must never reach :prod.
  @forbidden_dev_literals %{
    "SECRET_KEY_BASE" => [
      "1Tm0Lz/glhTKmCnt284nv+OUGMvuNHo1IRWYFXkafdDX3E6frvnas0DBytqhJkQQ",
      "R0hv8DBm2eLIGQsu63NgN+Na/ZLpvVaZ0lU3P2XHhYL7qwQf4o802taC0lfEF12L"
    ],
    "CLOAK_KEY" => [
      "4T4/f5PYK0d489Do8sNU8VNJHKD/1XVOLXyzHUlIkQY="
    ],
    "USER_SOCKET_SALT" => [
      "8PSILiaE",
      "27Dz+bCC"
    ],
    "TOKEN_SIGNING_SECRET" => [
      "xaas-dev-token-signing-secret-0123456789abcdef",
      "test-token-signing-secret-at-least-32-bytes-long-for-jwt-signing!!"
    ],
    "XAAS_A2A_OUTBOX_KEY" => [
      "xaas-dev-outbox-hmac-key-0123456789abcdef0123456789abcdef"
    ],
    "XAAS_A2A_BINDING_KEY" => [
      "xaas-dev-binding-hmac-key-0123456789abcdef0123456789abcdef"
    ],
    "XAAS_A2A_CLAIM_STORE_KEY" => [
      "xaas-dev-claimstore-hmac-key-0123456789abcdef0123456789abcdef"
    ],
    "ONETIME_REVOKE_KEY" => [
      "dev-only-onetime-revoke-key",
      "test-only-onetime-revoke-key-do-not-use-in-prod"
    ]
  }

  @cloak_placeholder_bytes Base.decode64!("4T4/f5PYK0d489Do8sNU8VNJHKD/1XVOLXyzHUlIkQY=")

  @weak_passwords MapSet.new([
                    "password",
                    "password123",
                    "admin",
                    "admin123",
                    "changeme",
                    "12345678",
                    "secret123",
                    "xaas"
                  ])

  @forbidden_hosts MapSet.new([
                     "localhost",
                     "127.0.0.1",
                     "::1",
                     "0.0.0.0",
                     "example.com"
                   ])

  @placeholder_markers ["REPLACE_ME", "CHANGEME", "CHANGE_ME", "YOUR_SECRET_HERE"]

  @type finding_kind ::
          :missing
          | :placeholder_value
          | :forbidden_dev_default
          | :weak_default
          | :too_short
          | :invalid_base64
          | :invalid_key_length
          | :key_reuse_with_cloak_key
          | :invalid_uri
          | :invalid_scheme
          | :missing_credentials
          | :missing_host
          | :forbidden_host
          | :missing_database
          | :cloudsql_query_host_unsupported
          | :invalid_socket_dir
          | :invalid_path
          | :trailing_slash
          | :unexpected_query_or_fragment
          | :relative_path
          | :ephemeral_tmp_path
          | :wildcard_cors_origin
          | :insecure_cors_origin

  @type finding :: %{
          var: String.t(),
          kind: finding_kind(),
          reason: String.t()
        }

  @type report :: %{
          status: :ok | :refused,
          checked_vars: [String.t()],
          passed_vars: [String.t()],
          failed_vars: [String.t()],
          findings: [finding()],
          counts: %{optional(finding_kind()) => non_neg_integer()}
        }

  defmodule Error do
    @moduledoc "Raised by `Smalt.ServengineSim.ProdEnvContract.validate!/2` on refusal."
    defexception [:report]

    @impl true
    def message(%__MODULE__{report: report}) do
      Smalt.ServengineSim.ProdEnvContract.format_report(report)
    end
  end

  @doc "Canonical core `:prod` env/secret variable names."
  @spec required_vars(keyword()) :: [String.t()]
  def required_vars(opts \\ []) do
    if Keyword.get(opts, :include_runtime_extras, false) do
      @core_vars ++ @runtime_extra_vars
    else
      @core_vars
    end
  end

  @doc "Canonical `XAAS_A2A_*_KEY` variable names."
  @spec a2a_key_vars() :: [String.t()]
  def a2a_key_vars, do: @a2a_key_vars

  @doc "Committed `xaas` dev/test literal values refused in `:prod`."
  @spec dev_placeholders() :: %{String.t() => [String.t()]}
  def dev_placeholders, do: @forbidden_dev_literals

  @doc """
  Validates `env` (defaults to `System.get_env/0`) against the `xaas` `:prod`
  env+secret contract.

  Options:
    * `:include_runtime_extras` - when `true`, also requires `ONETIME_REVOKE_KEY`,
      `INTERNAL_API_TOKEN`, `XAAS_A2A_DATA_DIR`, and `CORS_ORIGINS` (default `false`).
  """
  @spec validate(map(), keyword()) :: {:ok, report()} | {:refused, report()}
  def validate(env \\ System.get_env(), opts \\ []) when is_map(env) and is_list(opts) do
    include_extras? = Keyword.get(opts, :include_runtime_extras, false)
    extra_a2a_keys = discover_extra_a2a_keys(env)

    checked_vars =
      required_vars(include_runtime_extras: include_extras?)
      |> Kernel.++(extra_a2a_keys)
      |> Kernel.++(present_optional_extras(env, include_extras?))
      |> Enum.uniq()

    findings =
      []
      |> Kernel.++(check_database_url(Map.get(env, "DATABASE_URL")))
      |> Kernel.++(check_secret_key_base(Map.get(env, "SECRET_KEY_BASE")))
      |> Kernel.++(check_cloak_and_blind_index(Map.get(env, "CLOAK_KEY"), Map.get(env, "BLIND_INDEX_KEY")))
      |> Kernel.++(check_user_socket_salt(Map.get(env, "USER_SOCKET_SALT")))
      |> Kernel.++(check_token_signing_secret(Map.get(env, "TOKEN_SIGNING_SECRET")))
      |> Kernel.++(check_a2a_base_url(Map.get(env, "A2A_BASE_URL")))
      |> Kernel.++(check_a2a_keys(env, @a2a_key_vars ++ extra_a2a_keys))
      |> Kernel.++(check_admin_password(Map.get(env, "ADMIN_PASSWORD")))
      |> Kernel.++(check_runtime_extras(env, include_extras?))

    report = build_report(checked_vars, findings)

    case report.status do
      :ok -> {:ok, report}
      :refused -> {:refused, report}
    end
  end

  @doc """
  Like `validate/2`, returning the report on `:ok` or raising
  `Smalt.ServengineSim.ProdEnvContract.Error` on `:refused`.
  """
  @spec validate!(map(), keyword()) :: report()
  def validate!(env \\ System.get_env(), opts \\ []) do
    case validate(env, opts) do
      {:ok, report} -> report
      {:refused, report} -> raise Error, report: report
    end
  end

  @doc "Formats a human-readable summary of a validation report without leaking secret values."
  @spec format_report(report()) :: String.t()
  def format_report(%{status: :ok, checked_vars: vars}) do
    "PROD_ENV_CONTRACT OK: #{length(vars)} variable(s) validated, 0 findings"
  end

  def format_report(%{status: :refused, checked_vars: vars, findings: findings}) do
    lines =
      Enum.map(findings, fn %{var: var, kind: kind, reason: reason} ->
        "  - [#{kind}] #{var}: #{reason}"
      end)

    Enum.join(
      [
        "PROD_ENV_CONTRACT REFUSED: #{length(findings)} finding(s) across #{length(vars)} variable(s)"
        | lines
      ],
      "\n"
    )
  end

  # -- per-variable checks -----------------------------------------------------

  defp check_database_url(raw) do
    with {:ok, val} <- require_non_blank("DATABASE_URL", raw),
         :ok <- reject_placeholder("DATABASE_URL", val) do
      validate_database_uri(val)
    else
      {:finding, f} -> [f]
    end
  end

  defp validate_database_uri(raw) do
    uri = URI.parse(raw)
    query = if is_binary(uri.query), do: URI.decode_query(uri.query), else: %{}

    []
    |> add_if(
      uri.scheme not in ["ecto", "postgres", "postgresql"],
      finding("DATABASE_URL", :invalid_scheme, "scheme must be ecto, postgres, or postgresql")
    )
    |> add_if(
      not valid_userinfo?(uri.userinfo),
      finding("DATABASE_URL", :missing_credentials, "userinfo must supply non-empty user:password")
    )
    |> add_if(
      not non_blank?(uri.host),
      finding("DATABASE_URL", :missing_host, "URI host must be non-empty (Ecto.InvalidURLError)")
    )
    |> add_if(
      not valid_db_path?(uri.path),
      finding("DATABASE_URL", :missing_database, "URI path must include a non-empty database name")
    )
    |> add_if(
      Map.has_key?(query, "host"),
      finding(
        "DATABASE_URL",
        :cloudsql_query_host_unsupported,
        "query parameter ?host= is rejected by Ecto/Postgrex; use ?socket_dir=/cloudsql/..."
      )
    )
    |> add_if(
      Map.has_key?(query, "socket_dir") and not valid_socket_dir?(Map.get(query, "socket_dir")),
      finding(
        "DATABASE_URL",
        :invalid_socket_dir,
        "socket_dir query parameter must be an absolute path"
      )
    )
  end

  defp check_secret_key_base(raw) do
    check_min_length_secret("SECRET_KEY_BASE", raw, 64)
  end

  defp check_cloak_and_blind_index(cloak_raw, blind_raw) do
    {cloak_findings, cloak_bytes} = check_cloak_key(cloak_raw)
    {blind_findings, blind_bytes} = check_blind_index_key(blind_raw)

    separation_findings =
      if is_binary(cloak_bytes) and is_binary(blind_bytes) and
           Plug.Crypto.secure_compare(cloak_bytes, blind_bytes) do
        [
          finding(
            "BLIND_INDEX_KEY",
            :key_reuse_with_cloak_key,
            "BLIND_INDEX_KEY must be cryptographically separate from CLOAK_KEY"
          )
        ]
      else
        []
      end

    cloak_findings ++ blind_findings ++ separation_findings
  end

  defp check_cloak_key(raw) do
    with {:ok, val} <- require_non_blank("CLOAK_KEY", raw),
         :ok <- reject_placeholder("CLOAK_KEY", val),
         :ok <- reject_dev_literal("CLOAK_KEY", val),
         {:ok, bytes} <- decode_base64("CLOAK_KEY", val) do
      cond do
        Plug.Crypto.secure_compare(bytes, @cloak_placeholder_bytes) ->
          {[
             finding(
               "CLOAK_KEY",
               :forbidden_dev_default,
               "CLOAK_KEY must not match the committed Xaas.Vault dev placeholder"
             )
           ], bytes}

        byte_size(bytes) != 32 ->
          {[
             finding(
               "CLOAK_KEY",
               :invalid_key_length,
               "CLOAK_KEY must decode to exactly 32 raw bytes for AES-256-GCM"
             )
           ], bytes}

        true ->
          {[], bytes}
      end
    else
      {:finding, f} -> {[f], nil}
    end
  end

  defp check_blind_index_key(raw) do
    with {:ok, val} <- require_non_blank("BLIND_INDEX_KEY", raw),
         :ok <- reject_placeholder("BLIND_INDEX_KEY", val),
         {:ok, bytes} <- decode_base64("BLIND_INDEX_KEY", val) do
      if byte_size(bytes) < 32 do
        {[
           finding(
             "BLIND_INDEX_KEY",
             :invalid_key_length,
             "BLIND_INDEX_KEY must decode to >= 32 raw bytes for HMAC-SHA256"
           )
         ], bytes}
      else
        {[], bytes}
      end
    else
      {:finding, f} -> {[f], nil}
    end
  end

  defp check_user_socket_salt(raw) do
    check_min_length_secret("USER_SOCKET_SALT", raw, 16)
  end

  defp check_token_signing_secret(raw) do
    check_min_length_secret("TOKEN_SIGNING_SECRET", raw, 32)
  end

  defp check_a2a_base_url(raw) do
    with {:ok, val} <- require_non_blank("A2A_BASE_URL", raw),
         :ok <- reject_placeholder("A2A_BASE_URL", val) do
      validate_a2a_uri(val)
    else
      {:finding, f} -> [f]
    end
  end

  defp validate_a2a_uri(raw) do
    uri = URI.parse(raw)

    []
    |> add_if(
      uri.scheme != "https",
      finding("A2A_BASE_URL", :invalid_scheme, "A2A_BASE_URL must use https scheme in :prod")
    )
    |> add_if(
      not non_blank?(uri.host),
      finding("A2A_BASE_URL", :missing_host, "A2A_BASE_URL must include a non-empty host")
    )
    |> add_if(
      non_blank?(uri.host) and forbidden_prod_host?(uri.host),
      finding("A2A_BASE_URL", :forbidden_host, "A2A_BASE_URL must not target loopback/dev host")
    )
    |> add_if(
      not is_binary(uri.path) or not String.starts_with?(uri.path, "/") or uri.path == "/",
      finding("A2A_BASE_URL", :invalid_path, "A2A_BASE_URL must carry a non-root mount path (e.g. /a2a)")
    )
    |> add_if(
      is_binary(uri.path) and byte_size(uri.path) > 1 and String.ends_with?(uri.path, "/"),
      finding("A2A_BASE_URL", :trailing_slash, "A2A_BASE_URL must not end with '/'")
    )
    |> add_if(
      uri.query != nil or uri.fragment != nil,
      finding(
        "A2A_BASE_URL",
        :unexpected_query_or_fragment,
        "A2A_BASE_URL must not contain a query string or fragment"
      )
    )
  end

  defp check_a2a_keys(env, keys) do
    Enum.flat_map(keys, fn var ->
      raw = Map.get(env, var)

      with {:ok, val} <- require_non_blank(var, raw),
           :ok <- reject_placeholder(var, val),
           :ok <- reject_dev_literal(var, val),
           {:ok, bytes} <- decode_base64(var, val) do
        if byte_size(bytes) < 32 do
          [finding(var, :invalid_key_length, "#{var} must decode to >= 32 raw bytes")]
        else
          []
        end
      else
        {:finding, f} -> [f]
      end
    end)
  end

  defp check_admin_password(raw) do
    with {:ok, val} <- require_non_blank("ADMIN_PASSWORD", raw),
         :ok <- reject_placeholder("ADMIN_PASSWORD", val) do
      trimmed = String.trim(val)

      cond do
        byte_size(trimmed) < 8 ->
          [
            finding(
              "ADMIN_PASSWORD",
              :too_short,
              "ADMIN_PASSWORD must be at least 8 bytes (Xaas.ServEngine.ProdBootstrap)"
            )
          ]

        MapSet.member?(@weak_passwords, String.downcase(trimmed)) ->
          [
            finding(
              "ADMIN_PASSWORD",
              :weak_default,
              "ADMIN_PASSWORD must not use a trivial default password"
            )
          ]

        true ->
          []
      end
    else
      {:finding, f} -> [f]
    end
  end

  defp check_runtime_extras(env, include_extras?) do
    onetime =
      if include_extras? or Map.has_key?(env, "ONETIME_REVOKE_KEY") do
        check_min_length_secret("ONETIME_REVOKE_KEY", Map.get(env, "ONETIME_REVOKE_KEY"), 32)
      else
        []
      end

    internal_token =
      if include_extras? or Map.has_key?(env, "INTERNAL_API_TOKEN") do
        check_min_length_secret("INTERNAL_API_TOKEN", Map.get(env, "INTERNAL_API_TOKEN"), 32)
      else
        []
      end

    data_dir =
      if include_extras? or Map.has_key?(env, "XAAS_A2A_DATA_DIR") do
        check_data_dir("XAAS_A2A_DATA_DIR", Map.get(env, "XAAS_A2A_DATA_DIR"))
      else
        []
      end

    cors =
      if include_extras? or Map.has_key?(env, "CORS_ORIGINS") do
        check_cors_origins(Map.get(env, "CORS_ORIGINS"), include_extras?)
      else
        []
      end

    onetime ++ internal_token ++ data_dir ++ cors
  end

  defp check_data_dir(var, raw) do
    with {:ok, val} <- require_non_blank(var, raw),
         :ok <- reject_placeholder(var, val) do
      expanded = Path.expand(val)

      cond do
        not String.starts_with?(val, "/") ->
          [finding(var, :relative_path, "#{var} must be an absolute persistent path")]

        expanded == "/tmp" or String.starts_with?(expanded, "/tmp/") or
          expanded == "/var/tmp" or String.starts_with?(expanded, "/var/tmp/") ->
          [finding(var, :ephemeral_tmp_path, "#{var} must never point into /tmp or /var/tmp")]

        true ->
          []
      end
    else
      {:finding, f} -> [f]
    end
  end

  defp check_cors_origins(raw, required?) do
    cond do
      is_nil(raw) and required? ->
        [finding("CORS_ORIGINS", :missing, "CORS_ORIGINS must be set when runtime extras are enforced")]

      not is_binary(raw) or String.trim(raw) == "" ->
        []

      true ->
        raw
        |> String.split(",", trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.flat_map(&validate_cors_origin/1)
    end
  end

  defp validate_cors_origin("*"),
    do: [finding("CORS_ORIGINS", :wildcard_cors_origin, "CORS_ORIGINS must not contain '*' in :prod")]

  defp validate_cors_origin(origin) do
    uri = URI.parse(origin)

    cond do
      uri.scheme != "https" or not non_blank?(uri.host) ->
        [
          finding(
            "CORS_ORIGINS",
            :insecure_cors_origin,
            "every CORS_ORIGINS entry must be an https:// origin"
          )
        ]

      forbidden_prod_host?(uri.host) ->
        [
          finding(
            "CORS_ORIGINS",
            :forbidden_host,
            "CORS_ORIGINS must not allow loopback/dev hosts in :prod"
          )
        ]

      true ->
        []
    end
  end

  # -- shared primitive checks -------------------------------------------------

  defp check_min_length_secret(var, raw, min_bytes) do
    with {:ok, val} <- require_non_blank(var, raw),
         :ok <- reject_placeholder(var, val),
         :ok <- reject_dev_literal(var, val) do
      if byte_size(val) < min_bytes do
        [finding(var, :too_short, "#{var} must be at least #{min_bytes} bytes")]
      else
        []
      end
    else
      {:finding, f} -> [f]
    end
  end

  defp require_non_blank(var, raw) when is_binary(raw) do
    if String.trim(raw) == "" do
      {:finding, finding(var, :missing, "#{var} is required and cannot be blank")}
    else
      {:ok, raw}
    end
  end

  defp require_non_blank(var, _raw) do
    {:finding, finding(var, :missing, "#{var} is required in :prod")}
  end

  defp reject_placeholder(var, val) do
    upper = String.upcase(val)

    if Enum.any?(@placeholder_markers, &String.contains?(upper, &1)) do
      {:finding, finding(var, :placeholder_value, "#{var} contains an unreplaced template placeholder")}
    else
      :ok
    end
  end

  defp reject_dev_literal(var, val) do
    literals = Map.get(@forbidden_dev_literals, var, [])

    if Enum.any?(literals, &Plug.Crypto.secure_compare(val, &1)) do
      {:finding, finding(var, :forbidden_dev_default, "#{var} uses a committed dev/test literal")}
    else
      :ok
    end
  end

  defp decode_base64(var, val) do
    case Base.decode64(String.trim(val)) do
      {:ok, bytes} ->
        {:ok, bytes}

      :error ->
        {:finding, finding(var, :invalid_base64, "#{var} must be valid standard base64")}
    end
  end

  defp valid_userinfo?(userinfo) when is_binary(userinfo) do
    case String.split(userinfo, ":", parts: 2) do
      [user, pass] -> user != "" and pass != ""
      _ -> false
    end
  end

  defp valid_userinfo?(_), do: false

  defp valid_db_path?(path) when is_binary(path) do
    String.starts_with?(path, "/") and String.trim(String.trim_leading(path, "/")) != ""
  end

  defp valid_db_path?(_), do: false

  defp valid_socket_dir?(dir) when is_binary(dir) do
    trimmed = String.trim(dir)
    trimmed != "" and String.starts_with?(trimmed, "/")
  end

  defp valid_socket_dir?(_), do: false

  defp forbidden_prod_host?(host) when is_binary(host) do
    down = String.downcase(host)

    MapSet.member?(@forbidden_hosts, down) or
      String.ends_with?(down, ".local") or
      String.ends_with?(down, ".localhost")
  end

  defp non_blank?(val) when is_binary(val), do: String.trim(val) != ""
  defp non_blank?(_), do: false

  defp discover_extra_a2a_keys(env) do
    env
    |> Map.keys()
    |> Enum.filter(fn key ->
      is_binary(key) and Regex.match?(@a2a_key_pattern, key) and key not in @a2a_key_vars
    end)
    |> Enum.sort()
  end

  defp present_optional_extras(_env, true), do: []

  defp present_optional_extras(env, false) do
    Enum.filter(@runtime_extra_vars, &Map.has_key?(env, &1))
  end

  defp add_if(list, true, item), do: [item | list]
  defp add_if(list, false, _item), do: list

  defp finding(var, kind, reason), do: %{var: var, kind: kind, reason: reason}

  defp build_report(checked_vars, findings) do
    ordered_findings = Enum.reverse(findings)

    failed_set =
      ordered_findings
      |> Enum.map(& &1.var)
      |> MapSet.new()

    failed_vars = Enum.filter(checked_vars, &MapSet.member?(failed_set, &1))
    passed_vars = Enum.reject(checked_vars, &MapSet.member?(failed_set, &1))

    counts =
      Enum.reduce(ordered_findings, %{}, fn %{kind: kind}, acc ->
        Map.update(acc, kind, 1, &(&1 + 1))
      end)

    %{
      status: if(ordered_findings == [], do: :ok, else: :refused),
      checked_vars: checked_vars,
      passed_vars: passed_vars,
      failed_vars: failed_vars,
      findings: ordered_findings,
      counts: counts
    }
  end
end
