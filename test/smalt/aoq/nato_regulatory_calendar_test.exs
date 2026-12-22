defmodule Smalt.Aoq.NatoRegulatoryCalendarTest do
  use ExUnit.Case, async: true

  @anchor ~D[2026-12-21]

  @expected [
    {:eu_cra_art_14, ~D[2026-09-11], -101},
    {:eo_14412_s6c_far_pqc_proposed, ~D[2026-12-19], -2},
    {:tradewinds_cso_cutoff, ~D[2026-12-31], 10},
    {:cnsa_2_0_nss_new_acquisitions, ~D[2027-01-01], 11},
    {:dow_fy27_release_2, ~D[2027-01-06], 16},
    {:eu_data_act_art_29, ~D[2027-01-12], 22},
    {:cisa_cbom_far_vdp, ~D[2027-03-19], 88},
    {:eu_cra_annex_1_full, ~D[2027-12-11], 355},
    {:cnsa_2_0_phase_out, ~D[2030-12-31], 1471},
    {:cnsa_2_0_full_mandate, ~D[2031-12-31], 1836}
  ]

  test "exact 10 NATO regulatory day deltas relative to 2026-12-21" do
    assert length(@expected) == 10

    assert Enum.map(@expected, fn {_key, _date, delta} -> delta end) ==
             [-101, -2, 10, 11, 16, 22, 88, 355, 1471, 1836]

    for {_key, date, delta} <- @expected do
      assert Date.diff(date, @anchor) == delta
    end
  end

  test "dates are strictly ascending with unique deltas" do
    dates = Enum.map(@expected, fn {_key, date, _delta} -> date end)
    deltas = Enum.map(@expected, fn {_key, _date, delta} -> delta end)

    assert dates == Enum.uniq(dates)
    assert dates == Enum.sort(dates, Date)
    assert deltas == Enum.sort(deltas)

    assert Enum.all?(Enum.chunk_every(dates, 2, 1, :discard), fn [a, b] ->
             Date.compare(a, b) == :lt
           end)
  end

  test "red witness: off-by-one dates do not match expected deltas" do
    for {_key, date, delta} <- @expected do
      refute Date.diff(Date.add(date, 1), @anchor) == delta
      refute Date.diff(Date.add(date, -1), @anchor) == delta
    end
  end
end
