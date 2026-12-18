defmodule Smalt.Rates.AbsPool do
  @moduledoc """
  ABS loan-tape barrel: PoolBackedSecurity pool of receivables whose principal
  sum equals pool principal (integer cents), with SOFR+spread tranche pricing
  in bps integer math.
  """

  alias Smalt.Rates.NyFed

  @doc "Split `principal_cents` into `n` receivables; sum is exactly principal."
  def pool(id, principal_cents, n)
      when is_integer(principal_cents) and principal_cents > 0 and is_integer(n) and n > 0 do
    base = div(principal_cents, n)
    extra = rem(principal_cents, n)

    recs =
      for i <- 1..n do
        %{
          "receivable_id" => "#{id}-R#{String.pad_leading(Integer.to_string(i), 4, "0")}",
          "principal_cents" => base + if(i <= extra, do: 1, else: 0)
        }
      end

    %{"type" => "PoolBackedSecurity", "pool_id" => id, "principal_cents" => principal_cents, "receivables" => recs}
  end

  def balanced?(%{"principal_cents" => p, "receivables" => r})
      when is_integer(p) and p >= 0 and is_list(r) do
    balanced_sum(r, 0, p)
  end

  def balanced?(_), do: false

  defp balanced_sum([], acc, target), do: acc == target

  defp balanced_sum([item | rest], acc, target) when is_map(item) do
    case Map.get(item, "principal_cents") do
      v when is_integer(v) and v >= 0 -> balanced_sum(rest, acc + v, target)
      _ -> false
    end
  end

  defp balanced_sum(_, _, _), do: false

  @doc """
  Tranches: list of {name, share_bps, spread_bps}; shares must total 10_000.

  Interest rule: pool-level interest = floor(sum(amt_i * coupon_i) / 120_000).
  Each tranche but the last gets floor(amt_i * coupon_i / 120_000); the LAST tranche
  receives the remainder cents, so tranche interest sums exactly to pool-level interest.
  """
  def price(pool, tranches, sofr_bps \\ NyFed.latest_bps(:sofr)) do
    p = if is_map(pool), do: Map.get(pool, "principal_cents")

    if not is_integer(p) or p < 0,
      do: raise(ArgumentError, "principal_cents must be a non-negative integer")

    if not is_integer(sofr_bps),
      do: raise(ArgumentError, "sofr_bps must be an integer")

    share_sum = validate_tranches!(tranches, 0)

    if share_sum != 10_000,
      do: raise(ArgumentError, "shares must sum to 10000 bps")

    last = length(tranches) - 1

    {rows, _} =
      tranches
      |> Enum.with_index()
      |> Enum.map_reduce(0, fn {{name, share, spread}, i}, acc ->
        amt = if i == last, do: p - acc, else: div(p * share, 10_000)
        coupon = sofr_bps + spread

        {%{
           "tranche" => name,
           "principal_cents" => amt,
           "coupon_bps" => coupon,
           "monthly_interest_cents" => Integer.floor_div(amt * coupon, 10_000 * 12)
         }, acc + amt}
      end)

    pool_interest =
      Integer.floor_div(Enum.sum(for r <- rows, do: r["principal_cents"] * r["coupon_bps"]), 10_000 * 12)

    {init, [final]} = Enum.split(rows, -1)
    assigned = Enum.sum(for r <- init, do: r["monthly_interest_cents"])
    init ++ [Map.put(final, "monthly_interest_cents", pool_interest - assigned)]
  end

  defp validate_tranches!([], sum), do: sum

  defp validate_tranches!([{_, s, sp} | rest], sum)
       when is_integer(s) and s >= 0 and is_integer(sp) do
    validate_tranches!(rest, sum + s)
  end

  defp validate_tranches!(_, _),
    do: raise(ArgumentError, "tranches must be {name, non_neg_share_bps, spread_bps} tuples")
end
