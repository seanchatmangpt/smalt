defmodule Smalt.Aoq.NifHolderPqcTest do
  @moduledoc """
  PQC posture gate (v26.11.6 lane 13): `pqc: false` default; pqc-on with
  an incapable NIF refuses typed — never a quiet classical fallback.
  """

  use ExUnit.Case, async: false

  test "pqc off by default: gate is :ok with classical framing lawful" do
    assert :ok == Smalt.Aoq.NifHolder.pqc_gate()
    pqc? = :smalt |> Application.get_env(:aoq, []) |> Keyword.get(:pqc, false)
    assert pqc? == false, "config :smalt, :aoq must default pqc: false"
  end

  @impl_key {Smalt.Aoq.NifHolder, :impl}

  # Tuple key: restored in on_exit to the saved impl (Stub when none was set).
  defp set_impl(mod), do: apply(:persistent_term, :put, [@impl_key, mod])

  test "pqc on + incapable NIF refuses typed, never a quiet fallback" do
    prev = Application.get_env(:smalt, :aoq)
    Application.put_env(:smalt, :aoq, enabled: true, port: 9093, pqc: true)

    on_exit(fn ->
      if prev == nil do
        Application.delete_env(:smalt, :aoq)
      else
        Application.put_env(:smalt, :aoq, prev)
      end
    end)

    assert {:error, {:pqc_nif_incapable, Smalt.Aoq.Nif.Stub}} ==
             Smalt.Aoq.NifHolder.pqc_gate()
  end

  test "pqc on + capable NIF admits" do
    defmodule CapableNif do
      @behaviour Smalt.Aoq.Nif

      @impl true
      def pqc_capable?, do: true

      @impl true
      def parse(_frame), do: {:error, :unused_in_court}

      @impl true
      def encode(_term), do: {:error, :unused_in_court}
    end

    prev = Application.get_env(:smalt, :aoq)
    prev_impl = :persistent_term.get(@impl_key, nil)
    Application.put_env(:smalt, :aoq, enabled: true, port: 9093, pqc: true)
    set_impl(CapableNif)

    on_exit(fn ->
      if prev == nil do
        Application.delete_env(:smalt, :aoq)
      else
        Application.put_env(:smalt, :aoq, prev)
      end

      set_impl(prev_impl || Smalt.Aoq.Nif.Stub)
    end)

    assert :ok == Smalt.Aoq.NifHolder.pqc_gate()
  end
end

defmodule Smalt.Aoq.QuicNifTest do
  use ExUnit.Case, async: false

  # The gate must agree with the loader's own witness: the staged-artifact
  # branch can only be true when loaded?/0 is true.
  test "load_status and loaded? agree" do
    status = Smalt.Aoq.Quic.Nif.load_status()

    case status do
      {:loaded, _path} -> assert Smalt.Aoq.Quic.Nif.loaded?()
      {:stub, _reason} -> refute Smalt.Aoq.Quic.Nif.loaded?()
    end
  end

  test "gate task module exposes run/1" do
    assert Code.ensure_loaded?(Mix.Tasks.Smalt.Aoq.NifGate)
    assert function_exported?(Mix.Tasks.Smalt.Aoq.NifGate, :run, 1)
  end
end
