defmodule Smalt.Aoq.NatoRegulatoryCalendar do
  @moduledoc """
  Canonical 10-milestone NATO / PQC / cyber-regulatory calendar for `AoQ v26.12.21`.

  All signed day deltas are computed relative to the anchor date `~D[2026-12-21]`
  via `Date.diff(target_date, anchor_date())`.
  """

  @anchor_date ~D[2026-12-21]

  @type entry :: %{
          id: atom(),
          date: Date.t(),
          authority: String.t(),
          milestone: String.t()
        }

  @entries [
    %{
      id: :eu_cra_art_14,
      date: ~D[2026-09-11],
      authority: "EU Cyber Resilience Act",
      milestone: "Article 14 vulnerability and incident reporting obligations apply"
    },
    %{
      id: :eo_14412_s6c,
      date: ~D[2026-12-19],
      authority: "US Executive Order 14412",
      milestone: "Section 6(c) FAR post-quantum cryptography proposed rule milestone"
    },
    %{
      id: :oid_aoq_ttl,
      date: ~D[2026-12-31],
      authority: "AoQ Governance",
      milestone: "AoQ OID/TTL schema registration epoch"
    },
    %{
      id: :cnsa_2_0_nss,
      date: ~D[2027-01-01],
      authority: "NSA CNSA 2.0",
      milestone: "National Security Systems new acquisitions support CNSA 2.0"
    },
    %{
      id: :dow_fy27_rel2,
      date: ~D[2027-01-06],
      authority: "DoW FY27",
      milestone: "DoW FY27 Release 2 readiness milestone"
    },
    %{
      id: :eu_data_act,
      date: ~D[2027-01-12],
      authority: "EU Data Act",
      milestone: "Article 29 cloud switching fee prohibition cutoff"
    },
    %{
      id: :cisa_cbom_far_vdp,
      date: ~D[2027-03-19],
      authority: "CISA / FAR",
      milestone: "CISA CBOM and FAR vulnerability disclosure policy milestone"
    },
    %{
      id: :eu_cra_annex_1,
      date: ~D[2027-12-11],
      authority: "EU Cyber Resilience Act",
      milestone: "Annex I essential cybersecurity requirements full application"
    },
    %{
      id: :cnsa_2_0_phase_out,
      date: ~D[2030-12-31],
      authority: "NSA CNSA 2.0",
      milestone: "CNSA 2.0 legacy algorithm phase-out deadline"
    },
    %{
      id: :cnsa_2_0_full_mandate,
      date: ~D[2031-12-31],
      authority: "NSA CNSA 2.0",
      milestone: "CNSA 2.0 full exclusive mandate"
    }
  ]

  @entries_by_id Map.new(@entries, fn entry -> {entry.id, entry} end)

  @doc """
  Returns the canonical anchor date (`~D[2026-12-21]`).
  """
  @spec anchor_date() :: Date.t()
  def anchor_date, do: @anchor_date

  @doc """
  Returns all 10 regulatory calendar entries in chronological order.
  """
  @spec entries() :: [entry()]
  def entries, do: @entries

  @doc """
  Looks up a single regulatory calendar entry by its `id` atom.
  """
  @spec fetch(atom()) :: {:ok, entry()} | {:error, :not_found}
  def fetch(id) when is_atom(id) do
    case Map.fetch(@entries_by_id, id) do
      {:ok, entry} -> {:ok, entry}
      :error -> {:error, :not_found}
    end
  end

  @doc """
  Computes the signed day delta relative to `anchor_date/0` (`~D[2026-12-21]`).

  Accepts a `Date.t()`, a calendar entry map containing `:date`, or a known
  entry `id` atom. Positive values indicate dates after the anchor; negative
  values indicate dates before the anchor. Raises `ArgumentError` for unknown
  entry `id` atoms.
  """
  @spec days_from_anchor(Date.t() | %{date: Date.t()} | atom()) :: integer()
  def days_from_anchor(%Date{} = date) do
    Date.diff(date, @anchor_date)
  end

  def days_from_anchor(%{date: %Date{} = date}) do
    Date.diff(date, @anchor_date)
  end

  def days_from_anchor(id) when is_atom(id) do
    case Map.fetch(@entries_by_id, id) do
      {:ok, %{date: date}} ->
        Date.diff(date, @anchor_date)

      :error ->
        raise ArgumentError, "unknown NATO regulatory calendar entry id: #{inspect(id)}"
    end
  end
end
