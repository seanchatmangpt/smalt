defmodule Smalt.Aoq.WireAmplificationTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.WireAmplification

  @expected_rows [
    {256, 0, 4, 448},
    {1350, 58, 22, 1600},
    {4080, 16, 64, 4288},
    {16_384, 0, 256, 16_576},
    {65_536, 0, 1024, 65_728}
  ]

  test "exposes 192 B prefix and 64 B morsel constants" do
    assert WireAmplification.prefix_bytes() == 192
    assert WireAmplification.morsel_bytes() == 64
  end

  describe "metrics/1" do
    test "computes exact pad_bytes, morsels, total_bytes, and amplification for reference payloads" do
      for {payload_bytes, pad_bytes, morsels, total_bytes} <- @expected_rows do
        result = WireAmplification.metrics(payload_bytes)

        assert result.payload_bytes == payload_bytes
        assert result.pad_bytes == pad_bytes
        assert result.morsels == morsels
        assert result.total_bytes == total_bytes
        assert_in_delta result.amplification, total_bytes / payload_bytes, 1.0e-12
      end
    end

    test "red witness: rejects non-positive or non-integer payload sizes" do
      for invalid <- [0, -1, -64, 1.5, "256"] do
        assert_raise FunctionClauseError, fn ->
          WireAmplification.metrics(invalid)
        end
      end
    end
  end

  describe "table/0" do
    test "returns exact metrics for all five reference payload sizes in order" do
      rows = WireAmplification.table()
      assert length(rows) == 5

      observed =
        Enum.map(rows, fn row ->
          {row.payload_bytes, row.pad_bytes, row.morsels, row.total_bytes}
        end)

      assert observed == @expected_rows
    end
  end
end
