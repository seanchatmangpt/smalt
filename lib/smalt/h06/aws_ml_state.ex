defmodule Smalt.H06.AwsMl.State do
  @moduledoc """
  Supervised Agent holding AWS ML plane state: Transcribe jobs and
  vocabularies, Rekognition liveness sessions, and the logical clock `seq`.
  `reset/0` restores the pristine state (vocabularies re-seeded from
  `Smalt.H06.Vocab`).
  """
  use Agent

  alias Smalt.H06.Vocab

  def start_link(_opts \\ []), do: Agent.start_link(&init_state/0, name: __MODULE__)

  def init_state do
    vocabs = Map.new(Vocab.default_vocabularies(), fn n -> {n, %{"VocabularyName" => n, "LanguageCode" => "en-US", "VocabularyState" => "READY", "LastModifiedTime" => Vocab.logical_clock_base() + 0.0}} end)
    %{seq: 0, jobs: %{}, vocabs: vocabs, sessions: %{}}
  end

  defp ensure do
    case Process.whereis(__MODULE__) do
      pid when is_pid(pid) ->
        :ok

      nil ->
        case Process.whereis(Smalt.Supervisor) do
          pid when is_pid(pid) ->
            case Supervisor.start_child(Smalt.Supervisor, __MODULE__) do
              {:ok, _} ->
                :ok

              {:error, {:already_started, _}} ->
                :ok

              {:error, reason} ->
                raise "#{inspect(__MODULE__)} failed to start under Smalt.Supervisor: #{inspect(reason)}"
            end

          nil ->
            raise "#{inspect(__MODULE__)} is not running and Smalt.Supervisor is unavailable"
        end
    end
  end

  @doc "fun :: state -> {reply, new_state}; atomic."
  def update(fun) do
    ensure()
    Agent.get_and_update(__MODULE__, fun)
  end

  def reset do
    ensure()
    Agent.update(__MODULE__, fn _ -> init_state() end)
  end
end
