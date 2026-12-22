defmodule Smalt.Aoq.Cnsa2ProfileGuard do
  @moduledoc """
  Strict allowlist guard for cryptographic algorithm admission by AoQ profile ID.

  Pure Elixir with zero I/O. Enforces a fail-closed allowlist (never a denylist):
  - Profile `0x0014` (`cnsa2-nss`) admits only the 8 canonical CNSA 2.0 algorithms:
    `sha-512`, `aes-256-gcm`, `aes-256-gmac`, `hkdf-sha-512`,
    `ml-kem-1024`, `ml-dsa-87`, `lms`, and `xmss`.
  - Profile `0x0015` (`eu-nato-hybrid`) additionally admits `slh-dsa-sha2-256f`
    and `slh-dsa`.
  - All other profiles and all non-allowlisted algorithms fail closed with `0xE820`.
  """

  @refusal_code 0xE820
  @cnsa2_profile_id 0x0014
  @eu_nato_hybrid_profile_id 0x0015

  @cnsa2_allowlist MapSet.new([
                     "sha-512",
                     "aes-256-gcm",
                     "aes-256-gmac",
                     "hkdf-sha-512",
                     "ml-kem-1024",
                     "ml-dsa-87",
                     "lms",
                     "xmss"
                   ])

  @eu_nato_hybrid_allowlist MapSet.union(
                              @cnsa2_allowlist,
                              MapSet.new([
                                "slh-dsa-sha2-256f",
                                "slh-dsa"
                              ])
                            )

  @type profile_id :: non_neg_integer()
  @type refusal_reason :: :unknown_profile | :algorithm_not_in_cnsa2_allowlist
  @type refusal :: {:error, {:refusal, 0xE820, refusal_reason()}}

  @doc """
  Returns the `MapSet` of canonical algorithms admitted for profile `0x0014` (`cnsa2-nss`).
  """
  @spec cnsa2_allowlist() :: MapSet.t(String.t())
  def cnsa2_allowlist, do: @cnsa2_allowlist

  @doc """
  Returns `{:ok, allowlist}` for a known profile ID, or `{:error, {:refusal, 0xE820, :unknown_profile}}`.
  """
  @spec allowlist_for_profile(term()) :: {:ok, MapSet.t(String.t())} | refusal()
  def allowlist_for_profile(@cnsa2_profile_id), do: {:ok, @cnsa2_allowlist}
  def allowlist_for_profile(@eu_nato_hybrid_profile_id), do: {:ok, @eu_nato_hybrid_allowlist}
  def allowlist_for_profile(_profile_id), do: {:error, {:refusal, @refusal_code, :unknown_profile}}

  @doc """
  Admits `alg` under `profile_id` using a strict allowlist and exact lowercase match after trim.

  Returns `{:ok, canonical_alg}` when admitted, or a `0xE820` refusal tuple on unknown
  profiles or algorithms outside the profile's allowlist.
  """
  @spec admit_algorithm(term(), term()) :: {:ok, String.t()} | refusal()
  def admit_algorithm(profile_id, alg) do
    with {:ok, allowlist} <- allowlist_for_profile(profile_id),
         {:ok, canonical} <- normalize_and_check(alg, allowlist) do
      {:ok, canonical}
    end
  end

  defp normalize_and_check(alg, allowlist) when is_binary(alg) do
    canonical = String.trim(alg)

    if MapSet.member?(allowlist, canonical) do
      {:ok, canonical}
    else
      {:error, {:refusal, @refusal_code, :algorithm_not_in_cnsa2_allowlist}}
    end
  end

  defp normalize_and_check(_alg, _allowlist) do
    {:error, {:refusal, @refusal_code, :algorithm_not_in_cnsa2_allowlist}}
  end
end
