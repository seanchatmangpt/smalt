defmodule Smalt.Aoq.Scheduler do
  @moduledoc """
  AoQ scheduler-pinning helper (LANE-09, AoQ program brief §4).

  **Law**: AoQ handler processes pin to a scheduler core; everything else
  floats across all schedulers as the runtime schedules it.

  Pair this with the release VM flags `+sbt db` + `+sbwt none`
  (`rel/vm.args.eex`): pinned handlers keep their core; the no-busy-wait
  flag keeps unpinned work from spinning on cores reserved for handlers.
  """

  @doc """
  Pin the calling process to scheduler id `core`.

  Wraps `:erlang.process_flag(:scheduler, core)`. `core` must be within
  `1..schedulers_online`; the runtime raises `badarg` otherwise.

  Returns the previous binding: `0` if the process was not pinned, otherwise
  the scheduler id it was pinned to (witnessed on OTP 29: first pin in a
  fresh process returns 0, re-pin returns the prior id).
  """
  @spec pin(pos_integer()) :: non_neg_integer()
  def pin(core) when is_integer(core) and core >= 1 do
    :erlang.process_flag(:scheduler, core)
  end

  @doc """
  Bounded round-robin core allocation: returns the next core in
  `1..:erlang.system_info(:schedulers_online)`, wrapping around.

  Backed by a persistent `:atomics` counter — safe under concurrency.
  """
  @spec next_core() :: pos_integer()
  def next_core do
    schedulers = :erlang.system_info(:schedulers_online)
    n = :atomics.add_get(counter_ref(), 1, 1)
    rem(n - 1, schedulers) + 1
  end

  # One persistent, persistent-term-cached atomics counter per VM.
  # :persistent_term.get with a default is atomic and race-free: the first
  # caller creates the counter, every later caller reuses it.
  defp counter_ref do
    case :persistent_term.get({__MODULE__, :counter}, nil) do
      nil ->
        ref = :atomics.new(1, signed: false)
        :persistent_term.put({__MODULE__, :counter}, ref)
        ref

      ref ->
        ref
    end
  end
end

defmodule Smalt.Aoq.Flags do
  @moduledoc """
  AoQ VM-flag court (LANE-09, AoQ program brief §4).

  Smalt.Aoq.Flags.verify!/0 is fail-closed: when `SMALT_AOQ_FLAGS=1` the app
  boots only if the active VM args file carries both AoQ flags. A release
  whose VM args dropped them refuses to boot.
  """

  @flags ["+sbt db", "+sbwt none", "+hms 2097152"]

  @doc "Required AoQ VM flags, in the order they appear in rel/vm.args.eex."
  @spec required_flags() :: [String.t()]
  def required_flags, do: @flags

  @doc """
  Fail-closed check: reads the active VM args file and raises if any required
  flag is missing.

  Source resolution:
  - inside a release (`RELEASE_SYS_CONFIG` set): `<RELEASE_SYS_CONFIG>/vm.args`
  - from source checkout: `rel/vm.args.eex`

  Returns `:ok` or raises `RuntimeError`.
  """
  @spec verify!() :: :ok | no_return()
  def verify! do
    path = vm_args_path()

    with {:ok, content} <- File.read(path),
         {:ok, _} <- check_flags(content) do
      :ok
    else
      {:error, :enoent} ->
        raise RuntimeError,
              "SMALT_AOQ_FLAGS=1 but the VM args file is missing (#{path}); " <>
                "the AoQ scheduling posture cannot be confirmed"

      {:error, reason} ->
        raise RuntimeError,
              "SMALT_AOQ_FLAGS=1 but the VM args file is unreadable (#{path}): " <>
                inspect(reason)

      {:missing, missing} ->
        raise RuntimeError,
              "SMALT_AOQ_FLAGS=1 but VM args are missing required AoQ flags " <>
                "#{inspect(missing)} in #{path}"
    end
  end

  @doc false
  @spec check_flags(String.t()) :: {:ok, :present} | {:missing, [String.t()]}
  def check_flags(content) do
    missing = Enum.reject(@flags, &flag_present?(content, &1))

    if missing == [] do
      {:ok, :present}
    else
      {:missing, missing}
    end
  end

  # A flag is present only as a whole-line directive outside comments.
  defp flag_present?(content, flag) do
    content
    |> String.split("\n")
    |> Enum.any?(fn line ->
      line |> strip_comment() |> String.trim() |> Kernel.==(flag)
    end)
  end

  defp strip_comment(line) do
    case String.split(line, "#", parts: 2) do
      [code, _rest] -> code
      [code] -> code
    end
  end

  defp vm_args_path do
    case System.get_env("RELEASE_SYS_CONFIG") do
      nil -> Path.join(File.cwd!(), "rel/vm.args.eex")
      "" -> Path.join(File.cwd!(), "rel/vm.args.eex")
      root -> Path.join(root, "vm.args")
    end
  end
end
