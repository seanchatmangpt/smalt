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
          {Collectable.t(), non_neg_integer()} | {:error, :timeout}
  def run(cmd, args, opts, timeout_ms) do
    task = Task.async(fn -> System.cmd(cmd, args, opts) end)

    case Task.yield(task, timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      nil -> {:error, :timeout}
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
      result -> result
    end
  end
end
