defmodule Smalt.FinOps.Calculator do
  @moduledoc """
  Avoided-spend tariff calculator. Pure, deterministic, no I/O.

  Honest port of the console finops precedent
  `workspace/lib/finops/calculator.ts` (Agent 14 finops lane): the
  `RETAIL_TARIFFS` table and the per-resource formula
  `count * (usd_per_hour * hours + usd_per_unit)` are transcribed 1:1 from
  the TypeScript source (hourly fees prorated at 730 h/mo). The TypeScript
  `computeAvoidedSpend` has no region dimension; the `region/1` multiplier
  table below is an Elixir-side extension (default `:eastus`, multiplier
  1.0). Where the TS contract throws `FinopsError('UNKNOWN_RESOURCE_TYPE')`,
  this port returns the typed `{:error, :unknown_resource}`.
  """

  # Exact integer micro-USD (1 USD = 1_000_000 micro-USD) — zero IEEE-754 floats.
  @micro_per_cent 10_000
  @hours_per_month 730
  @ms_per_hour 3_600_000

  @type resource_type ::
          :resource_group
          | :storage_account
          | :key_vault
          | :cosmos_serverless
          | :eventhub_standard
          | :servicebus_standard

  @type region :: :eastus | :westus2 | :northeurope | :southeastasia

  @typedoc "Exact integer tariff per resource unit in micro-USD (numerator/denominator for /730 proration)."
  @type tariff :: %{
          micro_usd_per_month: non_neg_integer(),
          micro_usd_per_hour: non_neg_integer(),
          micro_usd_per_unit: non_neg_integer(),
          note: String.t()
        }

  @retail_tariffs %{
    resource_group: %{
      micro_usd_per_month: 0,
      micro_usd_per_hour: 0,
      micro_usd_per_unit: 0,
      note: "Azure RG is free — management-plane construct only"
    },
    storage_account: %{
      micro_usd_per_month: 20_000,
      micro_usd_per_hour: 0,
      micro_usd_per_unit: 50_000,
      note: "$0.02/mo account fee (prorated /730) + $0.05/GB (1 GB per unit)"
    },
    key_vault: %{
      micro_usd_per_month: 0,
      micro_usd_per_hour: 0,
      micro_usd_per_unit: 30_000,
      note: "$0.03 per secret-version (standard tier)"
    },
    cosmos_serverless: %{
      micro_usd_per_month: 250_000,
      micro_usd_per_hour: 0,
      micro_usd_per_unit: 250_000,
      note: "$0.25 per M RU-s (negligible at 1 unit) + $0.25/GB (1 GB per unit)"
    },
    eventhub_standard: %{
      micro_usd_per_month: 0,
      micro_usd_per_hour: 30_000,
      micro_usd_per_unit: 0,
      note: "$0.03/hour standard tier; ingress events under included quota"
    },
    servicebus_standard: %{
      micro_usd_per_month: 0,
      micro_usd_per_hour: 50_000,
      micro_usd_per_unit: 0,
      note: "$0.05/hour per messaging unit; ops under included base quota"
    }
  }

  # Exact integer basis-point multipliers (10_000 bps = 1.00x).
  @region_multipliers_bps %{
    eastus: 10_000,
    westus2: 10_800,
    northeurope: 11_000,
    southeastasia: 11_600
  }

  @spec retail_tariffs :: %{resource_type() => tariff()}
  def retail_tariffs, do: @retail_tariffs

  @spec region_multiplier_bps(region()) :: pos_integer()
  def region_multiplier_bps(region) when is_map_key(@region_multipliers_bps, region),
    do: Map.fetch!(@region_multipliers_bps, region)

  @doc """
  Avoided tariff for `quantity` integer units of `resource_type` in `region`
  (default `:eastus`), metered over integer `hours` (default `1`).

  Uses exact integer micro-USD arithmetic (zero IEEE-754 floats).
  """
  @spec avoided_tariff_cents(resource_type() | atom(), non_neg_integer(), keyword()) ::
          {:ok, non_neg_integer()}
          | {:error,
             :unknown_resource
             | :unknown_region
             | :binary_float_forbidden
             | :invalid_quantity
             | :invalid_hours}
  def avoided_tariff_cents(resource_type, quantity, opts \\ [])

  def avoided_tariff_cents(_resource_type, quantity, _opts) when is_float(quantity),
    do: {:error, :binary_float_forbidden}

  def avoided_tariff_cents(_resource_type, quantity, _opts)
      when not is_integer(quantity) or quantity < 0,
      do: {:error, :invalid_quantity}

  def avoided_tariff_cents(resource_type, quantity, opts) when is_integer(quantity) and quantity >= 0 do
    region = Keyword.get(opts, :region, :eastus)
    hours = Keyword.get(opts, :hours, 1)

    cond do
      is_float(hours) ->
        {:error, :binary_float_forbidden}

      not is_integer(hours) or hours < 0 ->
        {:error, :invalid_hours}

      not is_map_key(@retail_tariffs, resource_type) ->
        {:error, :unknown_resource}

      not is_map_key(@region_multipliers_bps, region) ->
        {:error, :unknown_region}

      true ->
        tariff = Map.fetch!(@retail_tariffs, resource_type)
        mult_bps = region_multiplier_bps(region)
        # Scale by (hours_per_month * 10_000 * micro_per_cent) denominator for exact rounding.
        num =
          quantity *
            ((tariff.micro_usd_per_month + tariff.micro_usd_per_hour * @hours_per_month) * hours +
               tariff.micro_usd_per_unit * @hours_per_month) * mult_bps

        den = @hours_per_month * 10_000 * @micro_per_cent
        {:ok, div_round_half_up(num, den)}
    end
  end

  @doc """
  convenience: `avoided_tariff_cents/3` raising on unknown inputs,
  mirroring the TS `throw FinopsError` behaviour.
  """
  @spec avoided_tariff_cents!(resource_type() | atom(), non_neg_integer(), keyword()) ::
          non_neg_integer()
  def avoided_tariff_cents!(resource_type, quantity, opts \\ []) do
    case avoided_tariff_cents(resource_type, quantity, opts) do
      {:ok, cents} ->
        cents

      {:error, reason} ->
        raise ArgumentError,
              "finops: #{reason} (#{inspect(resource_type)}/#{inspect(opts[:region])})"
    end
  end

  @doc """
  Manifest form of the TS `computeAvoidedSpend` per-cycle term using exact integer
  micro-USD arithmetic (`durations_ms` / `3_600_000` and `/730` combined in one denominator).
  """
  @spec avoided_spend_cents([%{type: atom(), count: non_neg_integer()}], keyword()) ::
          {:ok, non_neg_integer()}
          | {:error,
             :unknown_resource
             | :binary_float_forbidden
             | :invalid_cycles
             | :invalid_durations_ms
             | :invalid_count}
  def avoided_spend_cents(resources, opts \\ []) when is_list(resources) do
    cycles = Keyword.get(opts, :cycles, 1)
    durations_ms = Keyword.get(opts, :durations_ms, 0)
    types = Enum.map(resources, & &1.type)

    cond do
      is_float(cycles) or is_float(durations_ms) or Enum.any?(resources, &is_float(&1.count)) ->
        {:error, :binary_float_forbidden}

      not is_integer(cycles) or cycles < 0 ->
        {:error, :invalid_cycles}

      not is_integer(durations_ms) or durations_ms < 0 ->
        {:error, :invalid_durations_ms}

      Enum.any?(resources, &(not is_integer(&1.count) or &1.count < 0)) ->
        {:error, :invalid_count}

      Enum.any?(types, &(!is_map_key(@retail_tariffs, &1))) ->
        {:error, :unknown_resource}

      true ->
        den = @hours_per_month * @ms_per_hour * @micro_per_cent

        total_num =
          Enum.reduce(resources, 0, fn r, acc ->
            t = Map.fetch!(@retail_tariffs, r.type)

            per_unit_num =
              (t.micro_usd_per_month + t.micro_usd_per_hour * @hours_per_month) * durations_ms +
                t.micro_usd_per_unit * @hours_per_month * @ms_per_hour

            acc + r.count * per_unit_num
          end)

        {:ok, div_round_half_up(total_num * cycles, den)}
    end
  end

  defp div_round_half_up(num, den)
       when is_integer(num) and num >= 0 and is_integer(den) and den > 0 do
    div(num + div(den, 2), den)
  end
end
