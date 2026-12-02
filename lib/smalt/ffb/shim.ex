defmodule Smalt.FFB.Shim do
  @moduledoc """
  Frontend-for-Backend (FFB) shim translating legacy Dataverse / Dynamics 365
  OData v9.x-shaped requests into local `Smalt.Raid.SovereignRaid` operations.

  Supported request shapes:
  - `POST   /api/data/v9.2/<entity_set>`         -> create record in SovereignRaid
  - `GET    /api/data/v9.2/<entity_set>(<id>)`   -> read record from SovereignRaid
  - `GET    /api/data/v9.2/<entity_set>`         -> list entity_set records
  - `PATCH  /api/data/v9.2/<entity_set>(<id>)`   -> merge-update record in SovereignRaid
  - `DELETE /api/data/v9.2/<entity_set>(<id>)`   -> delete record from SovereignRaid
  """

  alias Smalt.Raid.SovereignRaid

  @api_prefix "/api/data/v9.2/"

  @type request :: %{
          required(:method) => atom() | String.t(),
          required(:path) => String.t(),
          optional(:body) => map() | nil,
          optional(:headers) => map()
        }

  @type response :: %{
          status: pos_integer(),
          headers: map(),
          body: map() | nil
        }

  @doc """
  Handles a Dataverse/Dynamics-shaped request against a `Smalt.Raid.SovereignRaid` store.
  """
  @spec handle_request(GenServer.server(), request(), keyword()) ::
          {:ok, response()} | {:error, term()}
  def handle_request(store, %{method: method, path: path} = request, opts \\ []) do
    norm_method = normalize_method(method)
    body = Map.get(request, :body)

    case parse_path(path) do
      {:collection, entity_set} ->
        dispatch_collection(store, norm_method, entity_set, body, opts)

      {:entity, entity_set, id} ->
        dispatch_entity(store, norm_method, entity_set, id, body, opts)

      :invalid ->
        {:ok,
         %{
           status: 400,
           headers: %{"content-type" => "application/json"},
           body: %{
             "error" => %{
               "code" => "0x80040203",
               "message" => "Invalid Dataverse path: #{path}"
             }
           }
         }}
    end
  end

  # --- Collection routes ---

  defp dispatch_collection(store, :post, entity_set, body, _opts) when is_map(body) do
    id = extract_or_generate_id(entity_set, body)
    id_field = entity_id_field(entity_set)
    record = Map.put_new(body, id_field, id)
    key = raid_key(entity_set, id)

    with encoded <- JSON.encode!(record),
         {:ok, _stripe} <- SovereignRaid.put(store, key, encoded) do
      {:ok,
       %{
         status: 201,
         headers: %{
           "content-type" => "application/json",
           "odata-entityid" => "#{@api_prefix}#{entity_set}(#{id})"
         },
         body: record
       }}
    end
  end

  defp dispatch_collection(store, :get, entity_set, _body, opts) do
    prefix = "dataverse:#{entity_set}:"
    keys = SovereignRaid.list(store, prefix)

    records =
      Enum.reduce_while(keys, {:ok, []}, fn key, {:ok, acc} ->
        case SovereignRaid.get(store, key, opts) do
          {:ok, bin} ->
            {:cont, {:ok, [JSON.decode!(bin) | acc]}}

          {:error, reason} ->
            {:halt, {:error, reason}}
        end
      end)

    case records do
      {:ok, list} ->
        {:ok,
         %{
           status: 200,
           headers: %{"content-type" => "application/json"},
           body: %{
             "@odata.context" => "#{@api_prefix}$metadata##{entity_set}",
             "value" => Enum.reverse(list)
           }
         }}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp dispatch_collection(_store, _method, _entity_set, _body, _opts) do
    {:ok, method_not_allowed()}
  end

  # --- Entity routes ---

  defp dispatch_entity(store, :get, entity_set, id, _body, opts) do
    key = raid_key(entity_set, id)

    case SovereignRaid.get(store, key, opts) do
      {:ok, bin} ->
        {:ok,
         %{
           status: 200,
           headers: %{"content-type" => "application/json"},
           body: JSON.decode!(bin)
         }}

      {:error, :not_found} ->
        {:ok, not_found(entity_set, id)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp dispatch_entity(store, :patch, entity_set, id, body, opts) when is_map(body) do
    key = raid_key(entity_set, id)

    case SovereignRaid.get(store, key, opts) do
      {:ok, bin} ->
        merged = Map.merge(JSON.decode!(bin), body)

        with encoded <- JSON.encode!(merged),
             {:ok, _stripe} <- SovereignRaid.put(store, key, encoded) do
          {:ok, %{status: 204, headers: %{}, body: nil}}
        end

      {:error, :not_found} ->
        {:ok, not_found(entity_set, id)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp dispatch_entity(store, :delete, entity_set, id, _body, _opts) do
    key = raid_key(entity_set, id)

    case SovereignRaid.delete(store, key) do
      :ok ->
        {:ok, %{status: 204, headers: %{}, body: nil}}

      {:error, :not_found} ->
        {:ok, not_found(entity_set, id)}
    end
  end

  defp dispatch_entity(_store, _method, _entity_set, _id, _body, _opts) do
    {:ok, method_not_allowed()}
  end

  # --- Helpers ---

  defp parse_path(path) when is_binary(path) do
    case String.split(path, @api_prefix, parts: 2) do
      ["", rest] when rest != "" ->
        case Regex.run(~r/^([a-zA-Z0-9_]+)\(([^)]+)\)$/, rest) do
          [_, entity_set, id] -> {:entity, entity_set, id}
          nil ->
            if Regex.match?(~r/^[a-zA-Z0-9_]+$/, rest) do
              {:collection, rest}
            else
              :invalid
            end
        end

      _ ->
        :invalid
    end
  end

  defp normalize_method(m) when is_atom(m), do: m

  defp normalize_method(m) when is_binary(m) do
    m |> String.downcase() |> String.to_existing_atom()
  rescue
    ArgumentError -> :unknown
  end

  defp raid_key(entity_set, id), do: "dataverse:#{entity_set}:#{id}"

  defp entity_id_field(entity_set) do
    singular = String.trim_trailing(entity_set, "s")
    "#{singular}id"
  end

  defp extract_or_generate_id(entity_set, body) do
    id_field = entity_id_field(entity_set)
    Map.get(body, id_field) || Map.get(body, "id") || generate_guid()
  end

  defp generate_guid do
    <<a::32, b::16, c::16, d::16, e::48>> = :crypto.strong_rand_bytes(16)

    :io_lib.format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b", [a, b, c, d, e])
    |> IO.iodata_to_binary()
  end

  defp not_found(entity_set, id) do
    %{
      status: 404,
      headers: %{"content-type" => "application/json"},
      body: %{
        "error" => %{
          "code" => "0x80040217",
          "message" => "#{entity_set} with id #{id} does not exist"
        }
      }
    }
  end

  defp method_not_allowed do
    %{
      status: 405,
      headers: %{"content-type" => "application/json"},
      body: %{"error" => %{"code" => "0x80040200", "message" => "Method not allowed"}}
    }
  end
end
