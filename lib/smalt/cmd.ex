defmodule Smalt.Cmd do
  @moduledoc """
  Bounded subprocess execution helpers wrapping `System.cmd/3` with a hard timeout.
  """

  @doc """
  Runs `cmd` with `args` and `opts` inside a task bounded by `timeout_ms`.

  Returns `{output, exit_code}` on completion, or `{:error, :timeout}` if the
  command does not finish within `timeout_ms` milliseconds.
  """
  @spec run(binary(), [binary()], keyword(), timeout()) ::
          {Collectable.t(), non_neg_integer()} | {:error, :timeout} | {:exit, term()}
  def run(cmd, args, opts, timeout_ms) do
    parent = self()
    tag = make_ref()

    {pid, ref} =
      spawn_monitor(fn ->
        result = System.cmd(cmd, args, opts)
        send(parent, {tag, result})
      end)

    receive do
      {^tag, result} ->
        Process.demonitor(ref, [:flush])
        result

      {:DOWN, ^ref, :process, ^pid, reason} ->
        {:exit, reason}
    after
      timeout_ms ->
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
        after
          1_000 -> Process.demonitor(ref, [:flush])
        end

        {:error, :timeout}
    end
  end

  @doc """
  Runs `cmd` like `run/4`, normalizing timeouts to shell exit code 124:
  `{"command timed out after \#{timeout_ms}ms", 124}`.
  """
  @spec run_exit(binary(), [binary()], keyword(), timeout()) ::
          {Collectable.t(), non_neg_integer()}
  def run_exit(cmd, args, opts, timeout_ms) do
    case run(cmd, args, opts, timeout_ms) do
      {:error, :timeout} -> {"command timed out after #{timeout_ms}ms", 124}
      {:exit, reason} -> {"command exited abnormally: #{inspect(Smalt.SafeLog.reason_class(reason))}", 125}
      result -> result
    end
  end
end
