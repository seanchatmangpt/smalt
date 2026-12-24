defmodule Smalt.Aoq.BisExportGuardTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.BisExportGuard

  describe "evaluate/1" do
    test "allows :b1_self_class with no wait" do
      input = %{
        classification: :b1_self_class,
        profile_id: 0x0014,
        compressed_target_days: 0,
        ccats_filed: false,
        ccats_days_elapsed: 0
      }

      assert BisExportGuard.evaluate(input) == {:ok, :eligible_no_wait}
    end

    test "allows :b2_ccats when filed and 30 days elapsed" do
      input = %{
        classification: :b2_ccats,
        profile_id: 0x0014,
        compressed_target_days: 30,
        ccats_filed: true,
        ccats_days_elapsed: 30
      }

      assert BisExportGuard.evaluate(input) == {:ok, :eligible_ccats_wait_complete}
    end

    test "allows :b3_ccats when filed and 30 days elapsed" do
      input = %{
        classification: :b3_ccats,
        profile_id: 0x0014,
        compressed_target_days: 30,
        ccats_filed: true,
        ccats_days_elapsed: 30
      }

      assert BisExportGuard.evaluate(input) == {:ok, :eligible_ccats_wait_complete}
    end

    test "red witness: refuses profile 0x0015 compressed target bypass at 29 days elapsed for :b2_ccats" do
      input = %{
        classification: :b2_ccats,
        profile_id: 0x0015,
        compressed_target_days: 1,
        ccats_filed: true,
        ccats_days_elapsed: 29
      }

      assert BisExportGuard.evaluate(input) ==
               {:error, {:refusal, 0xE820, :bis_ccats_wait_incomplete}}
    end

    test "red witness: refuses profile 0x0015 compressed target bypass at 29 days elapsed for :b3_ccats" do
      input = %{
        classification: :b3_ccats,
        profile_id: 0x0015,
        compressed_target_days: 1,
        ccats_filed: true,
        ccats_days_elapsed: 29
      }

      assert BisExportGuard.evaluate(input) ==
               {:error, {:refusal, 0xE820, :bis_ccats_wait_incomplete}}
    end

    test "red witness: refuses :b2_ccats when ccats_filed is false even at 30 days elapsed" do
      input = %{
        classification: :b2_ccats,
        profile_id: 0x0015,
        compressed_target_days: 1,
        ccats_filed: false,
        ccats_days_elapsed: 30
      }

      assert BisExportGuard.evaluate(input) ==
               {:error, {:refusal, 0xE820, :bis_ccats_wait_incomplete}}
    end

    test "red witness: refuses :b3_ccats when ccats_filed is false even at 30 days elapsed" do
      input = %{
        classification: :b3_ccats,
        profile_id: 0x0014,
        compressed_target_days: 30,
        ccats_filed: false,
        ccats_days_elapsed: 30
      }

      assert BisExportGuard.evaluate(input) ==
               {:error, {:refusal, 0xE820, :bis_ccats_wait_incomplete}}
    end

    test "red witness: refuses unknown classification" do
      input = %{
        classification: :unknown_class,
        profile_id: 0x0014,
        compressed_target_days: 30,
        ccats_filed: true,
        ccats_days_elapsed: 30
      }

      assert BisExportGuard.evaluate(input) ==
               {:error, {:refusal, 0xE820, :invalid_bis_classification}}
    end
  end
end
