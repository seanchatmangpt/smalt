defmodule Smalt.Boot.Preflight.ValidateSbKey do
  @moduledoc "Preflight step: SBKEY fence (a sub-floor configured key refuses boot)."
  use Reactor.Step

  @impl true
  def run(_arguments, _context, _options) do
    :ok = Smalt.Amqp.SasVerifier.validate_boot_key!()
    {:ok, :validated}
  end

  @impl true
  def compensate(_reason, _arguments, _context, _options), do: :ok
end

defmodule Smalt.Boot.Preflight.VerifyAoqFlags do
  @moduledoc """
  Preflight step: LANE-09 opt-in fail-closed court. Under `SMALT_AOQ_FLAGS=1`
  the VM args must still carry `+sbt db` / `+sbwt none` or boot refuses.
  """
  use Reactor.Step

  @impl true
  def run(%{prior: :validated}, _context, _options) do
    if System.get_env("SMALT_AOQ_FLAGS") == "1" do
      :ok = Smalt.Aoq.Flags.verify!()
    end

    {:ok, :verified}
  end

  @impl true
  def compensate(_reason, _arguments, _context, _options), do: :ok
end

defmodule Smalt.Boot.Preflight.AttachTelemetry do
  @moduledoc "Preflight step: attaches the Smalt telemetry handlers (non-fatal to boot)."
  use Reactor.Step

  require Logger

  @impl true
  def run(%{prior: :verified}, _context, _options) do
    try do
      Smalt.Telemetry.attach()
      {:ok, :attached}
    rescue
      error ->
        Logger.warning(
          "Smalt.Boot.Preflight.AttachTelemetry failed (continuing boot): #{inspect(error.__struct__)}"
        )

        {:ok, :attached}
    catch
      kind, reason ->
        Logger.warning(
          "Smalt.Boot.Preflight.AttachTelemetry failed (continuing boot): #{inspect({kind, reason_class(reason)})}"
        )

        {:ok, :attached}
    end
  end

  @impl true
  def compensate(_reason, _arguments, _context, _options), do: :ok

  defp reason_class(reason) when is_atom(reason), do: reason
  defp reason_class(reason) when is_struct(reason), do: reason.__struct__

  defp reason_class(tuple) when is_tuple(tuple) and tuple_size(tuple) > 0 do
    tag = elem(tuple, 0)
    if is_atom(tag), do: tag, else: :tuple
  end

  defp reason_class(_), do: :other
end

defmodule Smalt.Boot.Preflight do
  @moduledoc """
  Reactor DAG for the boot checks that used to sit inline in
  `Smalt.Application.start/2`, in the same order:

      validate_sb_key -> verify_aoq_flags -> attach_telemetry

  Each step depends on its predecessor's result, so the order is a DAG edge,
  not a convention. A refusal (`validate_boot_key!/0` or `Flags.verify!/0`
  raising) surfaces from `run!/0` as a raise, exactly as before.

  Plain Reactor only — no Ash, no Ash signals.
  """
  use Reactor

  step :validate_sb_key, Smalt.Boot.Preflight.ValidateSbKey

  step :verify_aoq_flags, Smalt.Boot.Preflight.VerifyAoqFlags do
    argument(:prior, result(:validate_sb_key))
  end

  step :attach_telemetry, Smalt.Boot.Preflight.AttachTelemetry do
    argument(:prior, result(:verify_aoq_flags))
  end

  return(:attach_telemetry)

  @doc "Runs the preflight DAG synchronously; raises on any refusal."
  @spec run!() :: :attached
  def run! do
    case Reactor.run(__MODULE__, %{}, %{}, async?: false) do
      {:ok, :attached} -> :attached
      {:error, error} when is_exception(error) -> raise error
      other -> raise "Smalt.Boot.Preflight refused: #{inspect(other)}"
    end
  end
end
