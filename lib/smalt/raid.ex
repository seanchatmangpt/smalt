defmodule Smalt.Raid do
  @moduledoc """
  Public facade for 4-cloud Sovereign RAID (`k=3` data + `m=1` XOR parity)
  with crash-durable atomic local-disk persistence (`Smalt.Raid.L14FileBackend`).

  Delegates all codec and GenServer store operations to `Smalt.Raid.SovereignRaid`.
  """

  alias Smalt.Raid.SovereignRaid

  defdelegate clouds(), to: SovereignRaid
  defdelegate encode(payload), to: SovereignRaid
  defdelegate decode(stripe), to: SovereignRaid
  defdelegate simulate_outage(stripe, cloud_or_clouds), to: SovereignRaid
  defdelegate repair(stripe), to: SovereignRaid

  defdelegate child_spec(opts), to: SovereignRaid
  defdelegate start_link(opts \\ []), to: SovereignRaid
  defdelegate put(server, key, payload), to: SovereignRaid
  defdelegate get(server, key, opts \\ []), to: SovereignRaid
  defdelegate repair_key(server, key), to: SovereignRaid
  defdelegate delete(server, key), to: SovereignRaid
  defdelegate list(server, prefix \\ ""), to: SovereignRaid
  defdelegate set_offline_clouds(server, clouds), to: SovereignRaid
  defdelegate put_many(server, entries), to: SovereignRaid
  defdelegate delete_many(server, keys), to: SovereignRaid
  defdelegate put_if(server, key, payload, predicate_fn), to: SovereignRaid
  defdelegate delete_if(server, key, predicate_fn), to: SovereignRaid
end
