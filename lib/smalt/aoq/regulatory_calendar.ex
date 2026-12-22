defmodule Smalt.Aoq.RegulatoryCalendar do
  @moduledoc """
  Canonical 7-milestone PQC / regulatory calendar for `AoQ v26.12.21`.

  All day deltas are computed relative to the reference epoch `~D[2026-12-21]`
  by default (via `Date.diff(target_date, reference_date)`).
  """

  @reference_date ~D[2026-12-21]

  @type entry :: %{
          id: atom(),
          date: Date.t(),
          authority: String.t(),
          milestone: String.t()
        }

  @entries [
    %{
      id: :cnsa2_sw_fw_new,
      date: ~D[2025-01-01],
      authority: "NSA CNSA 2.0",
      milestone: "Software and firmware signing transitions to CNSA 2.0 (new acquisitions)"
    },
    %{
      id: :cnsa2_web_cloud_new,
      date: ~D[2025-01-01],
      authority: "NSA CNSA 2.0",
      milestone: "Web browsers, servers, and cloud services support CNSA 2.0"
    },
    %{
      id: :cnsa2_network_new,
      date: ~D[2026-01-01],
      authority: "NSA CNSA 2.0",
      milestone: "Traditional networking equipment supports CNSA 2.0"
    },
    %{
      id: :cnsa2_os_support,
      date: ~D[2027-01-01],
      authority: "NSA CNSA 2.0",
      milestone: "Operating systems support CNSA 2.0"
    },
    %{
      id: :cnsa2_sw_fw_exclusive,
      date: ~D[2030-01-01],
      authority: "NSA CNSA 2.0",
      milestone: "Software and firmware signing exclusively CNSA 2.0"
    },
    %{
      id: :cnsa2_exclusive_all,
      date: ~D[2033-01-01],
      authority: "NSA CNSA 2.0",
      milestone: "Full CNSA 2.0 exclusivity across web, cloud, networking, and OS"
    },
    %{
      id: :nist_pqc_disallow_legacy,
      date: ~D[2035-01-01],
      authority: "NIST IR 8547",
      milestone: "Quantum-vulnerable public-key algorithms disallowed"
    }
  ]

  @doc """
  Return the default reference date (`~D[2026-12-21]`).
  """
  @spec reference_date() :: Date.t()
  def reference_date, do: @reference_date

  @doc """
  Return all 7 regulatory calendar entries in chronological order.
  """
  @spec entries() :: [entry()]
  def entries, do: @entries

  @doc """
  Look up a single regulatory entry by its `id` atom.
  """
  @spec fetch(atom()) :: {:ok, entry()} | {:error, :not_found}
  def fetch(id) when is_atom(id) do
    case Enum.find(@entries, fn entry -> entry.id == id end) do
      nil -> {:error, :not_found}
      entry -> {:ok, entry}
    end
  end

  @doc """
  Compute the signed day delta `Date.diff(target_date, from_date)`.

  Positive values indicate future dates; negative values indicate past dates.
  """
  @spec days_until(Date.t(), Date.t()) :: integer()
  def days_until(%Date{} = target_date, %Date{} = from_date \\ @reference_date) do
    Date.diff(target_date, from_date)
  end

  @doc """
  Return all 7 regulatory entries augmented with `:days_from_reference`.
  """
  @spec deltas(Date.t()) :: [map()]
  def deltas(%Date{} = from_date \\ @reference_date) do
    Enum.map(@entries, fn entry ->
      Map.put(entry, :days_from_reference, Date.diff(entry.date, from_date))
    end)
  end
end
