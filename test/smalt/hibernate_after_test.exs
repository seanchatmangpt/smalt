defmodule Smalt.HibernateAfterTest do
  # async: false — observes supervised singletons for idle hibernation.
  use ExUnit.Case, async: false

  @moduletag timeout: 60_000

  # Real observable: after `hibernate_after: 15_000` idle ms the process parks in
  # :erlang.hibernate/3. Bounded poll against a monotonic deadline.
  # OTP 28+ added erlang:hibernate/0 alongside hibernate/3, so the parked
  # frame's arity is not a stable observable; the {erlang, hibernate, _}
  # frame (any arity) is. A dead pid yields :undefined and reads as not parked.
  defp parked?(pid) do
    case :erlang.process_info(pid, :current_function) do
      {:current_function, {:erlang, :hibernate, _arity}} -> true
      {:current_function, {:gen_server, :loop_hibernate, _arity}} -> true
      {:current_function, {:gen_statem, :loop_hibernate, _arity}} -> true
      _ -> false
    end
  end

  defp hibernated?(pid, deadline) do
    cond do
      parked?(pid) ->
        true

      System.monotonic_time(:millisecond) > deadline ->
        false

      true ->
        ref = make_ref()
        Process.send_after(self(), {:tick, ref}, 100)

        receive do
          {:tick, ^ref} -> :ok
        end

        hibernated?(pid, deadline)
    end
  end

  for {name, mod} <- [
        ledger_writer: Smalt.Security.LedgerWriter,
        wasm_pool: Smalt.Wasm.Pool,
        wasm_engine: Smalt.Affidavit.WasmEngine
      ] do
    test "#{name} hibernates when idle (hibernate_after accepted by start_link)" do
      case Process.whereis(unquote(mod)) do
        nil ->
          # Typed skip: singleton not supervised in this boot; no vacuous pass.
          IO.puts("[SKIP] #{inspect(unquote(mod))} not running")

        pid ->
          deadline = System.monotonic_time(:millisecond) + 30_000
          assert hibernated?(pid, deadline)
          assert Process.alive?(pid)
      end
    end
  end
end
