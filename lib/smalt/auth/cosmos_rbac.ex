defmodule Smalt.Auth.CosmosRbac do
  @moduledoc """
  ETS-backed store for Cosmos DB `Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments`.
  Consulted by `Smalt.Auth.Bearer` when a `type=aad` Cosmos request carries
  `x-ms-cosmos-account`.
  """

  @table :smalt_cosmos_sql_role_assignments

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        heir_opts =
          case Process.whereis(:init) do
            init when is_pid(init) -> [{:heir, init, []}]
            _ -> []
          end

        try do
          :ets.new(@table, [:set, :public, :named_table] ++ heir_opts)
        rescue
          ArgumentError -> @table
        end

      tid ->
        tid
    end
  end

  @spec put(String.t(), String.t(), map()) :: map()
  def put(account, name, record) when is_binary(account) and is_binary(name) and is_map(record) do
    ensure_table()
    :ets.insert(@table, {{String.downcase(account), String.downcase(name)}, record})
    record
  end

  @spec get(String.t(), String.t()) :: {:ok, map()} | :error
  def get(account, name) when is_binary(account) and is_binary(name) do
    ensure_table()

    case :ets.lookup(@table, {String.downcase(account), String.downcase(name)}) do
      [{_, record}] -> {:ok, record}
      [] -> :error
    end
  end

  @spec list(String.t()) :: [map()]
  def list(account) when is_binary(account) do
    ensure_table()
    acct = String.downcase(account)

    @table
    |> :ets.tab2list()
    |> Enum.flat_map(fn
      {{^acct, _}, rec} -> [rec]
      _ -> []
    end)
  end

  @spec delete(String.t(), String.t()) :: :ok
  def delete(account, name) when is_binary(account) and is_binary(name) do
    ensure_table()
    :ets.delete(@table, {String.downcase(account), String.downcase(name)})
    :ok
  end

  @spec authorized?(String.t(), String.t() | nil) :: boolean()
  def authorized?(account, principal_id)
      when is_binary(account) and is_binary(principal_id) and principal_id != "" do
    acct = String.downcase(account)
    pid = String.downcase(principal_id)

    list(acct)
    |> Enum.any?(fn rec ->
      rec_pid = get_in(rec, ["properties", "principalId"]) || ""
      String.downcase(rec_pid) == pid
    end)
  end

  def authorized?(_, _), do: false
end
