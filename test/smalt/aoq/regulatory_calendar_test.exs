defmodule Smalt.Aoq.RegulatoryCalendarTest do
  use ExUnit.Case, async: true

  @anchor ~D[2026-12-21]

  @expected [
    {:eu_cra_art_14, ~D[2026-09-11], -101},
    {:eo_14412_s6c_far_pqc_proposed, ~D[2026-12-19], -2},
    {:cnsa_2_0_nss_new_acquisitions, ~D[2027-01-01], 11},
    {:cisa_cbom_far_vdp, ~D[2027-03-19], 88},
    {:eu_cra_annex_1_full, ~D[2027-12-11], 355},
    {:cnsa_2_0_phase_out, ~D[2030-12-31], 1471},
    {:cnsa_2_0_full_mandate, ~D[2031-12-31], 1836}
  ]

  test "exact 7 regulatory day deltas relative to 2026-12-21" do
    assert length(@expected) == 7

    for {_key, date, delta} <- @expected do
      assert Date.diff(date, @anchor) == delta
    end
  end

  test "dates are strictly ascending" do
    dates = Enum.map(@expected, fn {_k, d, _delta} -> d end)
    assert dates == Enum.sort(dates, Date)
  end
end
