defmodule Smalt.Aoq.CraArt14Export do
  @moduledoc """
  Pure EU Cyber Resilience Act (CRA) Article 14 SLA record builder.

  Builds fail-closed reporting records for the three Art. 14 reporting stages:

    * `:early_warning_24h` — 86,400 seconds (24 hours)
    * `:notification_72h` — 259,200 seconds (72 hours)
    * `:final_report_14d` — 1,209,600 seconds (14 days)

  Enforces pure validation with zero I/O, zero mocks, and zero sleeps:

    * exact integer Unix timestamps (`detected_at_s`, `reported_at_s`)
    * clock-regression rejection (`reported_at_s < detected_at_s`)
    * SLA deadline enforcement (`reported_at_s - detected_at_s > limit`)
    * `severity` in `[:actively_exploited, :severe]`
    * `dcat_enabled == false` (refuses `true` with `{:error, :dcat_forbidden}`)
    * lowercase `sha512:` 128-hex `event_digest`
  """

  @sla_limits_s %{
    early_warning_24h: 86_400,
    notification_72h: 259_200,
    final_report_14d: 1_209_600
  }

  @valid_severities [:actively_exploited, :severe]
  @sha512_prefix "sha512:"
  @sha512_hex_len 128

  @type stage :: :early_warning_24h | :notification_72h | :final_report_14d
  @type severity :: :actively_exploited | :severe

  @type t :: %__MODULE__{
          stage: stage(),
          severity: severity(),
          detected_at_s: integer(),
          reported_at_s: integer(),
          elapsed_s: non_neg_integer(),
          sla_limit_s: pos_integer(),
          dcat_enabled: false,
          event_digest: String.t()
        }

  @type error_reason ::
          :invalid_input
          | :invalid_stage
          | :invalid_severity
          | :dcat_forbidden
          | :invalid_dcat_flag
          | :invalid_timestamp
          | :clock_regression
          | :sla_deadline_exceeded
          | :invalid_event_digest

  @enforce_keys [
    :stage,
    :severity,
    :detected_at_s,
    :reported_at_s,
    :elapsed_s,
    :sla_limit_s,
    :dcat_enabled,
    :event_digest
  ]
  defstruct @enforce_keys

  @doc """
  Builds a validated `%Smalt.Aoq.CraArt14Export{}` record from an input map.

  Required keys:

    * `:stage` — `:early_warning_24h | :notification_72h | :final_report_14d`
    * `:severity` — `:actively_exploited | :severe`
    * `:detected_at_s` — integer Unix timestamp in seconds
    * `:reported_at_s` — integer Unix timestamp in seconds
    * `:dcat_enabled` — must be `false`
    * `:event_digest` — `"sha512:"` followed by 128 lowercase hex characters
  """
  @spec build_report(map()) :: {:ok, t()} | {:error, error_reason()}
  def build_report(attrs) when is_map(attrs) do
    with {:ok, stage, sla_limit_s} <- fetch_stage(attrs),
         {:ok, severity} <- fetch_severity(attrs),
         :ok <- validate_dcat(attrs),
         {:ok, detected_at_s} <- fetch_timestamp(attrs, :detected_at_s),
         {:ok, reported_at_s} <- fetch_timestamp(attrs, :reported_at_s),
         {:ok, elapsed_s} <- validate_sla_window(detected_at_s, reported_at_s, sla_limit_s),
         {:ok, event_digest} <- fetch_sha512_digest(attrs) do
      {:ok,
       %__MODULE__{
         stage: stage,
         severity: severity,
         detected_at_s: detected_at_s,
         reported_at_s: reported_at_s,
         elapsed_s: elapsed_s,
         sla_limit_s: sla_limit_s,
         dcat_enabled: false,
         event_digest: event_digest
       }}
    end
  end

  def build_report(_attrs), do: {:error, :invalid_input}

  @spec sla_limit_s(stage()) :: {:ok, pos_integer()} | {:error, :invalid_stage}
  def sla_limit_s(stage) do
    case Map.fetch(@sla_limits_s, stage) do
      {:ok, limit} -> {:ok, limit}
      :error -> {:error, :invalid_stage}
    end
  end

  defp fetch_stage(attrs) do
    with {:ok, stage} <- fetch_key(attrs, :stage),
         {:ok, limit} <- sla_limit_s(stage) do
      {:ok, stage, limit}
    else
      _ -> {:error, :invalid_stage}
    end
  end

  defp fetch_severity(attrs) do
    case fetch_key(attrs, :severity) do
      {:ok, severity} when severity in @valid_severities -> {:ok, severity}
      _ -> {:error, :invalid_severity}
    end
  end

  defp validate_dcat(attrs) do
    case fetch_key(attrs, :dcat_enabled) do
      {:ok, false} -> :ok
      {:ok, true} -> {:error, :dcat_forbidden}
      _ -> {:error, :invalid_dcat_flag}
    end
  end

  defp fetch_timestamp(attrs, key) do
    case fetch_key(attrs, key) do
      {:ok, ts} when is_integer(ts) and ts >= 0 -> {:ok, ts}
      _ -> {:error, :invalid_timestamp}
    end
  end

  defp validate_sla_window(detected_at_s, reported_at_s, _sla_limit_s)
       when reported_at_s < detected_at_s do
    {:error, :clock_regression}
  end

  defp validate_sla_window(detected_at_s, reported_at_s, sla_limit_s) do
    elapsed_s = reported_at_s - detected_at_s

    if elapsed_s > sla_limit_s do
      {:error, :sla_deadline_exceeded}
    else
      {:ok, elapsed_s}
    end
  end

  defp fetch_sha512_digest(attrs) do
    case fetch_key(attrs, :event_digest) do
      {:ok, <<@sha512_prefix, hex::binary-size(@sha512_hex_len)>> = digest} ->
        if lowercase_hex?(hex), do: {:ok, digest}, else: {:error, :invalid_event_digest}

      _ ->
        {:error, :invalid_event_digest}
    end
  end

  defp lowercase_hex?(<<>>), do: true

  defp lowercase_hex?(<<byte, rest::binary>>)
       when byte in ?0..?9 or byte in ?a..?f do
    lowercase_hex?(rest)
  end

  defp lowercase_hex?(_), do: false

  defp fetch_key(attrs, key) do
    case Map.fetch(attrs, key) do
      {:ok, _} = ok -> ok
      :error -> :error
    end
  end
end
