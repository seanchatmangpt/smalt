defmodule Smalt.DataPlane.Blob.UserDelegationKey do
  @moduledoc """
  Azure Blob Storage User Delegation Key (`POST /{account}?restype=service&comp=userdelegationkey`).

  Mints a random 32-byte delegation key bound to the caller's Entra `oid`/`tid`
  and signed validity window (`Start`/`Expiry`), stores it in `:smalt_blob_udk`,
  and exposes `lookup/7` for `Smalt.Auth.Sas` User Delegation SAS verification.
  """

  @table :smalt_blob_udk

  @default_oid "00000000-0000-0000-0000-000000000001"
  @default_tid "00000000-0000-0000-0000-000000000000"

  def ensure_table do
    if :ets.info(@table) == :undefined do
      heir =
        case Process.whereis(:init) do
          init when is_pid(init) -> [{:heir, init, []}]
          _ -> []
        end

      try do
        :ets.new(
          @table,
          heir ++
            [
              :set,
              :public,
              :named_table,
              read_concurrency: true,
              write_concurrency: true
            ]
        )
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  def mint(account, xml_body, headers \\ %{}) when is_binary(account) and is_binary(xml_body) do
    ensure_table()

    with {:ok, start_s, _start_dt} <- extract_iso_tag(xml_body, "Start"),
         {:ok, expiry_s, expiry_dt} <- extract_iso_tag(xml_body, "Expiry") do
      {oid, tid} = extract_identity(headers)
      signed_version = Map.get(headers, "x-ms-version") || "2021-12-02"
      signed_service = "b"
      raw_key = :crypto.strong_rand_bytes(32)
      value_b64 = Base.encode64(raw_key)

      key = {
        wire_account(account),
        oid,
        tid,
        start_s,
        expiry_s,
        signed_service,
        signed_version
      }

      :ets.insert(@table, {key, %{raw_key: raw_key, expiry: expiry_dt}})

      xml =
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>" <>
          "<UserDelegationKey>" <>
          "<SignedOid>#{xml_escape(oid)}</SignedOid>" <>
          "<SignedTid>#{xml_escape(tid)}</SignedTid>" <>
          "<SignedStart>#{xml_escape(start_s)}</SignedStart>" <>
          "<SignedExpiry>#{xml_escape(expiry_s)}</SignedExpiry>" <>
          "<SignedService>#{signed_service}</SignedService>" <>
          "<SignedVersion>#{xml_escape(signed_version)}</SignedVersion>" <>
          "<Value>#{value_b64}</Value>" <>
          "</UserDelegationKey>"

      resp_headers = %{
        "content-type" => "application/xml",
        "x-ms-version" => signed_version
      }

      {:ok, 200, resp_headers, xml}
    end
  end

  def lookup(account, skoid, sktid, skt, ske, sks, skv)
      when is_binary(account) and is_binary(skoid) and is_binary(sktid) and
             is_binary(skt) and is_binary(ske) and is_binary(sks) and is_binary(skv) do
    ensure_table()
    key = {wire_account(account), skoid, sktid, skt, ske, sks, skv}

    case :ets.lookup(@table, key) do
      [{^key, record}] -> {:ok, record}
      _ -> :error
    end
  end

  def lookup(_, _, _, _, _, _, _), do: :error

  defp wire_account(account) when is_binary(account) do
    account |> String.split("/") |> List.last() |> String.downcase()
  end

  defp extract_iso_tag(xml, tag) do
    case Regex.run(~r/<#{tag}>([^<]+)<\/#{tag}>/, xml) do
      [_, raw] ->
        trimmed = String.trim(raw)

        case DateTime.from_iso8601(trimmed) do
          {:ok, dt, _offset} ->
            {:ok, trimmed, dt}

          {:error, _} ->
            {:error, 400, "InvalidXmlDocument", "Invalid ISO-8601 timestamp in <#{tag}>."}
        end

      _ ->
        {:error, 400, "InvalidXmlDocument", "Missing required <#{tag}> element in <KeyInfo>."}
    end
  end

  defp extract_identity(headers) when is_map(headers) do
    auth = Map.get(headers, "authorization") || ""
    fallback_tid = Smalt.Auth.TenantLaw.home_tenant()

    with "Bearer " <> token <- auth,
         [_hdr, payload_b64, _sig] <- String.split(String.trim(token), "."),
         {:ok, payload_json} <- Base.url_decode64(payload_b64, padding: false),
         {:ok, claims} when is_map(claims) <- Jason.decode(payload_json) do
      oid = Map.get(claims, "oid") || Map.get(claims, "sub") || @default_oid
      tid = Map.get(claims, "tid") || fallback_tid
      {to_string(oid), to_string(tid)}
    else
      _ -> {@default_oid, fallback_tid}
    end
  end

  defp extract_identity(_), do: {@default_oid, Smalt.Auth.TenantLaw.home_tenant()}

  defp xml_escape(s) when is_binary(s) do
    s
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end
end
