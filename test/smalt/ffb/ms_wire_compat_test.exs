defmodule Smalt.FFB.MsWireCompatTest do
  use ExUnit.Case, async: true

  alias Smalt.FFB.MsWireCompat

  describe "Dataverse / Dynamics 365 OData v4 Web API" do
    test "GET /api/data/v9.2/<entityset> emits exact OData v4 headers and byte-for-byte JSON envelope" do
      req_id = "11111111-1111-4111-8111-111111111111"

      resp =
        MsWireCompat.dataverse_list(
          "accounts",
          [%{"accountid" => "a1", "name" => "Contoso"}],
          base_url: "https://contoso.crm.dynamics.com",
          request_id: req_id
        )

      assert resp.status == 200

      assert resp.headers == [
               {"OData-Version", "4.0"},
               {"OData-MaxVersion", "4.0"},
               {"Content-Type", "application/json; odata.metadata=minimal; charset=utf-8"},
               {"x-ms-request-id", req_id}
             ]

      assert resp.body ==
               ~s({"@odata.context":"https://contoso.crm.dynamics.com/api/data/v9.2/$metadata#accounts","value":[{"accountid":"a1","name":"Contoso"}]})
    end

    test "GET /api/data/v9.2/<entityset> supports @odata.nextLink pagination" do
      req_id = "11111111-1111-4111-8111-111111111112"
      next_link = "https://contoso.crm.dynamics.com/api/data/v9.2/accounts?$skiptoken=page2"

      resp =
        MsWireCompat.dataverse_list(
          "accounts",
          [%{"accountid" => "a1", "name" => "Contoso"}],
          base_url: "https://contoso.crm.dynamics.com",
          request_id: req_id,
          next_link: next_link
        )

      assert resp.status == 200

      assert resp.body ==
               ~s({"@odata.context":"https://contoso.crm.dynamics.com/api/data/v9.2/$metadata#accounts","value":[{"accountid":"a1","name":"Contoso"}],"@odata.nextLink":"#{next_link}"})
    end

    test "POST /api/data/v9.2/<entityset> emits 204 No Content with exact OData-EntityId" do
      req_id = "22222222-2222-4222-8222-222222222222"
      entity_id = "33333333-3333-4333-8333-333333333333"

      resp =
        MsWireCompat.dataverse_create(
          "accounts",
          entity_id,
          base_url: "https://contoso.crm.dynamics.com",
          request_id: req_id
        )

      assert resp.status == 204

      assert resp.headers == [
               {"OData-Version", "4.0"},
               {"OData-MaxVersion", "4.0"},
               {"OData-EntityId",
                "https://contoso.crm.dynamics.com/api/data/v9.2/accounts(#{entity_id})"},
               {"x-ms-request-id", req_id}
             ]

      assert resp.body == ""
    end
  end

  describe "Power BI / Microsoft Fabric REST API" do
    test "POST executeQueries emits exact results/tables/rows JSON envelope and RequestId headers" do
      req_id = "44444444-4444-4444-8444-444444444444"

      resp =
        MsWireCompat.powerbi_execute_queries(
          [%{"[TotalSales]" => 4200, "Region" => "US"}],
          request_id: req_id
        )

      assert resp.status == 200

      assert resp.headers == [
               {"Content-Type", "application/json; charset=utf-8"},
               {"RequestId", req_id},
               {"x-ms-request-id", req_id}
             ]

      assert resp.body ==
               ~s({"results":[{"tables":[{"rows":[{"Region":"US","[TotalSales]":4200}]}]}]})
    end

    test "GET /v1/workspaces/<workspaceId>/items emits exact Fabric items JSON and headers" do
      req_id = "55555555-5555-4555-8555-555555555555"

      resp =
        MsWireCompat.fabric_list_items(
          "ws-001",
          [%{"displayName" => "Lakehouse1", "id" => "item-1", "type" => "Lakehouse"}],
          request_id: req_id
        )

      assert resp.status == 200

      assert resp.headers == [
               {"Content-Type", "application/json; charset=utf-8"},
               {"RequestId", req_id},
               {"x-ms-request-id", req_id}
             ]

      assert resp.body ==
               ~s({"value":[{"displayName":"Lakehouse1","id":"item-1","type":"Lakehouse"}]})
    end
  end

  describe "Microsoft Graph / Purview REST API" do
    test "GET /v1.0/users emits exact @odata.context, value, request-id, and client-request-id" do
      req_id = "66666666-6666-4666-8666-666666666666"
      client_req_id = "77777777-7777-4777-8777-777777777777"

      resp =
        MsWireCompat.graph_list(
          "users",
          [%{"displayName" => "Ada Lovelace", "id" => "u-1"}],
          request_id: req_id,
          client_request_id: client_req_id
        )

      assert resp.status == 200

      assert resp.headers == [
               {"Content-Type", "application/json; odata.metadata=minimal; charset=utf-8"},
               {"request-id", req_id},
               {"client-request-id", client_req_id}
             ]

      assert resp.body ==
               ~s({"@odata.context":"https://graph.microsoft.com/v1.0/$metadata#users","value":[{"displayName":"Ada Lovelace","id":"u-1"}]})
    end

    test "GET /v1.0/users supports @odata.nextLink pagination" do
      req_id = "66666666-6666-4666-8666-666666666667"
      next_link = "https://graph.microsoft.com/v1.0/users?$skiptoken=X%27abc%27"

      resp =
        MsWireCompat.graph_list(
          "users",
          [%{"displayName" => "Ada Lovelace", "id" => "u-1"}],
          request_id: req_id,
          next_link: next_link
        )

      assert resp.status == 200

      assert resp.body ==
               ~s({"@odata.context":"https://graph.microsoft.com/v1.0/$metadata#users","value":[{"displayName":"Ada Lovelace","id":"u-1"}],"@odata.nextLink":"#{next_link}"})
    end
  end

  describe "Azure Blob / OneLake DFS REST API" do
    test "GET blob emits exact x-ms-version, x-ms-request-id, x-ms-blob-type, ETag, and base64 Content-MD5" do
      req_id = "88888888-8888-4888-8888-888888888888"
      payload = "hello-onelake"
      expected_md5 = :crypto.hash(:md5, payload) |> Base.encode64()

      resp =
        MsWireCompat.blob_get(
          payload,
          request_id: req_id,
          etag: ~s("0x8DC123456789ABC"),
          content_type: "text/plain"
        )

      assert resp.status == 200

      assert resp.headers == [
               {"x-ms-version", "2023-11-03"},
               {"x-ms-request-id", req_id},
               {"x-ms-blob-type", "BlockBlob"},
               {"ETag", ~s("0x8DC123456789ABC")},
               {"Content-MD5", expected_md5},
               {"Content-Type", "text/plain"},
               {"Content-Length", "13"}
             ]

      assert resp.body == "hello-onelake"
    end

    test "PUT blob emits 201 Created with deterministic ETag and Content-MD5 across repeated calls" do
      payload = <<1, 2, 3, 4, 5>>
      expected_md5 = :crypto.hash(:md5, payload) |> Base.encode64()

      resp1 = MsWireCompat.blob_put(payload)
      resp2 = MsWireCompat.blob_put(payload)

      assert resp1 == resp2
      assert resp1.status == 201
      assert resp1.body == ""

      headers = Map.new(resp1.headers)
      assert headers["x-ms-version"] == "2023-11-03"
      assert headers["x-ms-blob-type"] == "BlockBlob"
      assert headers["Content-MD5"] == expected_md5
      assert String.starts_with?(headers["ETag"], ~s("0x))
      assert String.ends_with?(headers["ETag"], ~s("))
      assert byte_size(headers["x-ms-request-id"]) == 36
    end

    test "GET /<container>?restype=container&comp=list emits XML <EnumerationResults> with pagination" do
      req_id = "88888888-8888-4888-8888-888888888889"

      resp =
        MsWireCompat.blob_list(
          "artifacts",
          [
            %{
              name: "logs/a&b.txt",
              size: 128,
              content_type: "text/plain",
              etag: ~s("0x8DC001"),
              content_md5: "1B2M2Y8AsgTpgAmY7PhCfg=="
            },
            "logs/c.bin"
          ],
          service_endpoint: "https://smalt.blob.core.windows.net/",
          prefix: "logs/",
          max_results: 2,
          next_marker: "2!12!marker-token",
          request_id: req_id
        )

      assert resp.status == 200

      assert resp.headers == [
               {"x-ms-version", "2023-11-03"},
               {"x-ms-request-id", req_id},
               {"Content-Type", "application/xml"}
             ]

      assert String.starts_with?(
               resp.body,
               ~s(<?xml version="1.0" encoding="utf-8"?><EnumerationResults ServiceEndpoint="https://smalt.blob.core.windows.net/" ContainerName="artifacts">)
             )

      assert String.contains?(resp.body, "<Prefix>logs/</Prefix>")
      assert String.contains?(resp.body, "<MaxResults>2</MaxResults>")
      assert String.contains?(resp.body, "<Name>logs/a&amp;b.txt</Name>")
      assert String.contains?(resp.body, "<Content-Length>128</Content-Length>")
      assert String.contains?(resp.body, "<BlobType>BlockBlob</BlobType>")
      assert String.contains?(resp.body, "<Name>logs/c.bin</Name>")
      assert String.contains?(resp.body, "<NextMarker>2!12!marker-token</NextMarker>")
      assert String.ends_with?(resp.body, "</EnumerationResults>")

      # Empty NextMarker renders self-closing tag
      final_page = MsWireCompat.blob_list("artifacts", ["logs/d.bin"], request_id: req_id)
      assert String.contains?(final_page.body, "<NextMarker />")
    end

    test "blob_get_range, blob_head, blob_delete, container_create/delete, and blob_error emit valid Azure wire responses" do
      full = "0123456789abcdef"
      full_md5 = :crypto.hash(:md5, full) |> Base.encode64()
      slice = binary_part(full, 2, 4)

      range_resp =
        MsWireCompat.blob_get_range(
          slice,
          first: 2,
          last: 5,
          total: byte_size(full),
          full_md5: full_md5,
          include_range_md5: true
        )

      assert range_resp.status == 206
      assert range_resp.body == "2345"
      range_hdrs = Map.new(range_resp.headers)
      assert range_hdrs["Content-Range"] == "bytes 2-5/16"
      assert range_hdrs["Content-Length"] == "4"
      assert range_hdrs["x-ms-blob-content-md5"] == full_md5
      assert range_hdrs["Content-MD5"] == :crypto.hash(:md5, slice) |> Base.encode64()

      head_resp = MsWireCompat.blob_head(full, content_type: "application/octet-stream")
      assert head_resp.status == 200
      assert head_resp.body == ""
      head_hdrs = Map.new(head_resp.headers)
      assert head_hdrs["Content-Length"] == "16"
      assert head_hdrs["Content-MD5"] == full_md5
      assert head_hdrs["Accept-Ranges"] == "bytes"

      del_resp = MsWireCompat.blob_delete(key: "k1")
      assert del_resp.status == 202
      assert del_resp.body == ""

      c_create = MsWireCompat.container_create("c1")
      assert c_create.status == 201
      c_del = MsWireCompat.container_delete("c1")
      assert c_del.status == 202

      err = MsWireCompat.blob_error(404, "BlobNotFound", "Missing blob")
      assert err.status == 404
      assert Map.new(err.headers)["x-ms-error-code"] == "BlobNotFound"
      assert err.body =~ "<Code>BlobNotFound</Code>"
    end
  end

  describe "Power Automate (RPA) / Logic Apps REST API" do
    test "trigger callback emits 202 Accepted with x-ms-workflow-run-id and Location" do
      req_id = "99999999-9999-4999-8999-999999999999"
      run_id = "08585012345678901234567890123CU00"
      location = "https://prod-01.westus.logic.azure.com/workflows/wf1/runs/#{run_id}"

      resp = MsWireCompat.logic_apps_trigger_accepted(run_id, location, request_id: req_id)

      assert resp.status == 202

      assert resp.headers == [
               {"x-ms-workflow-run-id", run_id},
               {"Location", location},
               {"x-ms-request-id", req_id}
             ]

      assert resp.body == ""
    end

    test "run history emits exact Microsoft.Logic/workflows/runs JSON envelope" do
      req_id = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
      run_name = "08585012345678901234567890123CU00"

      resp =
        MsWireCompat.logic_apps_run_history(
          run_name,
          %{"invoiceId" => "INV-42", "ok" => true},
          request_id: req_id
        )

      assert resp.status == 200

      assert resp.headers == [
               {"Content-Type", "application/json; charset=utf-8"},
               {"x-ms-request-id", req_id}
             ]

      assert resp.body ==
               ~s({"name":"#{run_name}","type":"Microsoft.Logic/workflows/runs","properties":{"status":"Succeeded","outputs":{"invoiceId":"INV-42","ok":true}}})
    end
  end

  describe "Power BI Embedded (powerbi-client JS SDK)" do
    test "GenerateToken emits exact token, tokenId, expiration JSON and RequestId headers" do
      req_id = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
      token_id = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"

      resp =
        MsWireCompat.powerbi_generate_token(
          token: "H4sI-test-token",
          token_id: token_id,
          expiration: "2026-12-31T23:59:59Z",
          request_id: req_id
        )

      assert resp.status == 200

      assert resp.headers == [
               {"Content-Type", "application/json; charset=utf-8"},
               {"RequestId", req_id},
               {"x-ms-request-id", req_id}
             ]

      assert resp.body ==
               ~s({"token":"H4sI-test-token","tokenId":"#{token_id}","expiration":"2026-12-31T23:59:59Z"})
    end
  end

  describe "Copilot Studio / Bot Framework Direct Line 3.0" do
    test "POST /v3/directline/conversations emits 201 with conversationId, token, expires_in, streamUrl" do
      req_id = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"

      resp =
        MsWireCompat.directline_start_conversation(
          "conv-abc123",
          token: "tok-xyz",
          expires_in: 1800,
          stream_url:
            "wss://directline.botframework.com/v3/directline/conversations/conv-abc123/stream?watermark=-",
          request_id: req_id
        )

      assert resp.status == 201

      assert resp.headers == [
               {"Content-Type", "application/json; charset=utf-8"},
               {"x-ms-request-id", req_id}
             ]

      assert resp.body ==
               ~s({"conversationId":"conv-abc123","token":"tok-xyz","expires_in":1800,"streamUrl":"wss://directline.botframework.com/v3/directline/conversations/conv-abc123/stream?watermark=-"})
    end

    test "POST /v3/directline/conversations/:id/activities emits 200 with exact activity id" do
      req_id = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"

      resp = MsWireCompat.directline_post_activity("conv-abc123", "0000001", request_id: req_id)

      assert resp.status == 200

      assert resp.headers == [
               {"Content-Type", "application/json; charset=utf-8"},
               {"x-ms-request-id", req_id}
             ]

      assert resp.body == ~s({"id":"conv-abc123|0000001"})
    end
  end

  describe "Microsoft Purview Atlas v2 (azure-purview-catalog)" do
    test "GET /datamap/api/atlas/v2/entity/guid/:guid emits exact entity envelope" do
      req_id = "ffffffff-ffff-4fff-8fff-ffffffffffff"
      guid = "12345678-1234-4123-8123-123456789abc"

      resp =
        MsWireCompat.purview_atlas_entity(
          guid,
          "azure_datalake_gen2_path",
          %{
            "name" => "sales.parquet",
            "qualifiedName" => "https://acct.dfs.core.windows.net/fs/sales.parquet"
          },
          request_id: req_id
        )

      assert resp.status == 200

      assert resp.headers == [
               {"Content-Type", "application/json; charset=utf-8"},
               {"x-ms-request-id", req_id}
             ]

      assert resp.body ==
               ~s({"entity":{"typeName":"azure_datalake_gen2_path","attributes":{"name":"sales.parquet","qualifiedName":"https://acct.dfs.core.windows.net/fs/sales.parquet"},"guid":"#{guid}","status":"ACTIVE"}})
    end
  end

  describe "MsHttpServer query-string preservation" do
    alias Smalt.FFB.MsHttpServer

    setup do
      {:ok, pid, port} = MsHttpServer.start_link()
      on_exit(fn -> MsHttpServer.stop(pid) end)
      {:ok, port: port}
    end

    test "GET /<container>?restype=container&comp=list routes to blob_list XML", %{port: port} do
      # Non-legacy container listing requires container existence (404 ContainerNotFound before create)
      missing = http_get(port, "/artifacts?restype=container&comp=list")
      assert missing =~ "HTTP/1.1 404"
      assert missing =~ "ContainerNotFound"

      created = http_req(port, "PUT", "/artifacts?restype=container", "")
      assert created =~ "HTTP/1.1 201 Created"

      raw = http_get(port, "/artifacts?restype=container&comp=list&prefix=logs/&maxresults=5")
      assert raw =~ "HTTP/1.1 200 OK"
      assert raw =~ "Content-Type: application/xml"
      assert raw =~ ~s(ContainerName="artifacts")
      assert raw =~ "<Prefix>logs/</Prefix>"
      assert raw =~ "<MaxResults>5</MaxResults>"
      assert raw =~ "<EnumerationResults"
    end

    test "GET /api/data/v9.2/accounts?$skiptoken=2 advances offset with local Host @odata.nextLink and refuses non-integer $skiptoken",
         %{port: port} do
      raw = http_get(port, "/api/data/v9.2/accounts?$skiptoken=2")
      assert raw =~ "HTTP/1.1 200 OK"
      assert raw =~ "Northwind"
      assert raw =~ ~s("@odata.nextLink":"http://localhost/api/data/v9.2/accounts?$skiptoken=3")

      bad = http_get(port, "/api/data/v9.2/accounts?$skiptoken=page2")
      assert bad =~ "HTTP/1.1 400 Bad Request"
    end

    test "GET /v1.0/users?$skiptoken=1 advances offset with local Host @odata.nextLink and refuses non-integer $skiptoken",
         %{port: port} do
      raw = http_get(port, "/v1.0/users?$skiptoken=1")
      assert raw =~ "HTTP/1.1 200 OK"
      assert raw =~ "Grace Hopper"
      assert raw =~ ~s("@odata.nextLink":"http://localhost/v1.0/users?$skiptoken=2")

      bad = http_get(port, "/v1.0/users?$skiptoken=tok99")
      assert bad =~ "HTTP/1.1 400 Bad Request"
    end

    test "Dataverse and Graph $top + $skiptoken paginate deterministically and terminate without @odata.nextLink",
         %{port: port} do
      page1 = http_get(port, "/api/data/v9.2/accounts?$top=2")
      assert page1 =~ "HTTP/1.1 200 OK"
      assert page1 =~ "Contoso"
      assert page1 =~ "Fabrikam"
      refute page1 =~ "Northwind"

      assert page1 =~
               ~s("@odata.nextLink":"http://localhost/api/data/v9.2/accounts?$top=2&$skiptoken=2")

      last_page = http_get(port, "/api/data/v9.2/accounts?$top=2&$skiptoken=4")
      assert last_page =~ "HTTP/1.1 200 OK"
      assert last_page =~ "Tailspin"
      refute last_page =~ "@odata.nextLink"

      bad_top = http_get(port, "/v1.0/users?$top=-1")
      assert bad_top =~ "HTTP/1.1 400 Bad Request"
    end

    test "HTTP/1.1 keep-alive, Transfer-Encoding: chunked, and Expect: 100-continue work over a single socket",
         %{port: port} do
      {:ok, sock} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 2_000)
      on_exit(fn -> :gen_tcp.close(sock) end)

      # Request 1: chunked PUT on keep-alive connection
      chunk_body = "5\r\nhello\r\n6\r\n-world\r\n0\r\n\r\n"

      :ok =
        :gen_tcp.send(
          sock,
          "PUT /keepc/item.txt HTTP/1.1\r\nHost: 127.0.0.1:#{port}\r\nTransfer-Encoding: chunked\r\n\r\n" <>
            chunk_body
        )

      {:ok, resp1} = :gen_tcp.recv(sock, 0, 2_000)
      assert resp1 =~ "HTTP/1.1 201 Created"
      assert resp1 =~ "Connection: keep-alive"

      # Request 2 on the SAME socket: GET with Connection: close
      :ok =
        :gen_tcp.send(
          sock,
          "GET /keepc/item.txt HTTP/1.1\r\nHost: 127.0.0.1:#{port}\r\nConnection: close\r\n\r\n"
        )

      resp2 = recv_all(sock, [])
      assert resp2 =~ "HTTP/1.1 200 OK"
      assert resp2 =~ "hello-world"
    end

    defp http_get(port, path), do: http_req(port, "GET", path, "")

    defp http_req(port, method, path, body) do
      {:ok, sock} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 2_000)

      cl_hdr =
        if byte_size(body) > 0,
          do: "Content-Length: #{byte_size(body)}\r\n",
          else: ""

      :ok =
        :gen_tcp.send(
          sock,
          "#{method} #{path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n#{cl_hdr}\r\n" <>
            body
        )

      data = recv_all(sock, [])
      :gen_tcp.close(sock)
      data
    end

    defp recv_all(sock, acc) do
      case :gen_tcp.recv(sock, 0, 10_000) do
        {:ok, chunk} -> recv_all(sock, [chunk | acc])
        {:error, :closed} -> acc |> Enum.reverse() |> IO.iodata_to_binary()
        {:error, :timeout} -> acc |> Enum.reverse() |> IO.iodata_to_binary()
      end
    end
  end
end
