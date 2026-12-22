defmodule Smalt.Aoq.CraArt14ExportTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.CraArt14Export

  @base_ts 1_766_000_000
  @valid_sha512 "sha512:" <> String.duplicate("ab", 64)
  @truncated_sha512 "sha512:" <> String.duplicate("ab", 32)

  @sla_deadlines [
    {:early_warning_24h, :actively_exploited, 86_400},
    {:notification_72h, :severe, 259_200},
    {:final_report_14d, :actively_exploited, 1_209_600}
  ]

  defp base_input(overrides \\ %{}) do
    Map.merge(
      %{
        stage: :early_warning_24h,
        severity: :actively_exploited,
        detected_at_s: @base_ts,
        reported_at_s: @base_ts,
        event_digest: @valid_sha512,
        dcat_enabled: false
      },
      overrides
    )
  end

  describe "build_report/1 positive deadline boundaries" do
    for {stage, severity, deadline_s} <- @sla_deadlines do
      test "accepts #{stage} at exact #{deadline_s}s deadline boundary" do
        stage = unquote(stage)
        severity = unquote(severity)
        deadline_s = unquote(deadline_s)

        input =
          base_input(%{
            stage: stage,
            severity: severity,
            reported_at_s: @base_ts + deadline_s
          })

        assert {:ok, _report} = CraArt14Export.build_report(input)
      end
    end
  end

  describe "build_report/1 red witnesses" do
    for {stage, severity, deadline_s} <- @sla_deadlines do
      test "rejects #{stage} at +1s over #{deadline_s}s deadline" do
        stage = unquote(stage)
        severity = unquote(severity)
        deadline_s = unquote(deadline_s)

        input =
          base_input(%{
            stage: stage,
            severity: severity,
            reported_at_s: @base_ts + deadline_s + 1
          })

        assert {:error, :sla_deadline_exceeded} = CraArt14Export.build_report(input)
      end
    end

    test "rejects clock regression when reported_at_s < detected_at_s" do
      input = base_input(%{reported_at_s: @base_ts - 1})

      assert {:error, :clock_regression} = CraArt14Export.build_report(input)
    end

    test "rejects dcat_enabled: true" do
      input = base_input(%{dcat_enabled: true})

      assert {:error, :dcat_forbidden} = CraArt14Export.build_report(input)
    end

    test "rejects truncated 64-hex event_sha512" do
      input = base_input(%{event_digest: @truncated_sha512})

      assert {:error, _reason} = CraArt14Export.build_report(input)
    end
  end
end
