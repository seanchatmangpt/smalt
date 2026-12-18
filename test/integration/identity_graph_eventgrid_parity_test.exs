defmodule Smalt.Integration.IdentityGraphEventGridParityTest do
  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn

  alias Smalt.Amqp.CbsRouter
  alias Smalt.ArmGateway.Router, as: ArmRouter
  alias Smalt.EventGrid.BlobNotifier
  alias Smalt.Identity.OidcIdp

  describe "OIDC IdP discovery & Conditional Access claims" do
    test "discovery advertises end_session_endpoint and CA claims_supported" do
      conn =
        conn(:get, "/common/.well-known/openid-configuration")
        |> OidcIdp.call(OidcIdp.init([]))

      assert conn.status == 200
      doc = Jason.decode!(conn.resp_body)
      assert String.ends_with?(doc["end_session_endpoint"], "/common/oauth2/v2.0/logout")

      for claim <- ["acr", "amr", "auth_time", "groups", "roles"] do
        assert claim in doc["claims_supported"], "missing #{claim} in claims_supported"
      end
    end

    test "step-up authorize 302s directly with code and mints acr/amr/auth_time/groups/roles" do
      verifier = "v-" <> Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
      challenge = :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false)

      query =
        URI.encode_query(%{
          "client_id" => "athena-smalt",
          "redirect_uri" => "http://127.0.0.1:1/cb",
          "response_type" => "code",
          "scope" => "openid profile",
          "code_challenge" => challenge,
          "code_challenge_method" => "S256",
          "state" => "st-1",
          "acr_values" => "c1",
          "max_age" => "0"
        })

      auth_conn =
        conn(:get, "/common/authorize?" <> query)
        |> fetch_query_params()
        |> OidcIdp.call(OidcIdp.init([]))

      assert auth_conn.status == 302
      [loc] = get_resp_header(auth_conn, "location")
      params = URI.decode_query(URI.parse(loc).query)
      assert params["state"] == "st-1"
      assert is_binary(params["code"]) and params["code"] != ""

      tok_conn =
        conn(
          :post,
          "/common/oauth2/v2.0/token",
          URI.encode_query(%{
            "grant_type" => "authorization_code",
            "code" => params["code"],
            "client_id" => "athena-smalt",
            "redirect_uri" => "http://127.0.0.1:1/cb",
            "code_verifier" => verifier
          })
        )
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> OidcIdp.call(OidcIdp.init([]))

      assert tok_conn.status == 200
      %{"id_token" => id_token} = Jason.decode!(tok_conn.resp_body)
      [_, payload_b64, _] = String.split(id_token, ".")
      claims = payload_b64 |> Base.url_decode64!(padding: false) |> Jason.decode!()

      assert claims["acr"] == "c1"
      assert "mfa" in claims["amr"]
      assert is_integer(claims["auth_time"])
      assert is_list(claims["groups"])
      assert is_list(claims["roles"])
    end

    test "end_session_endpoint redirects to loopback post_logout_redirect_uri" do
      conn =
        conn(:get, "/common/oauth2/v2.0/logout?post_logout_redirect_uri=http://127.0.0.1:3000/bye&state=s9")
        |> fetch_query_params()
        |> OidcIdp.call(OidcIdp.init([]))

      assert conn.status == 302
      [loc] = get_resp_header(conn, "location")
      assert String.starts_with?(loc, "http://127.0.0.1:3000/bye")
      assert String.contains?(loc, "state=s9")
    end

    test "POST /common/oauth2/v2.0/register creates client (201), rejects duplicate (409), and allows registered post_logout_redirect_uri" do
      cid = "reg-client-#{System.unique_integer([:positive])}"
      post_logout = "https://courtroom-poc.example.test/signed-out"
      payload = Jason.encode!(%{client_id: cid, redirect_uris: ["http://127.0.0.1:1/cb"], post_logout_redirect_uris: [post_logout]})

      c1 =
        conn(:post, "/common/oauth2/v2.0/register", payload)
        |> put_req_header("content-type", "application/json")
        |> OidcIdp.call(OidcIdp.init([]))

      assert c1.status == 201

      c2 =
        conn(:post, "/common/oauth2/v2.0/register", payload)
        |> put_req_header("content-type", "application/json")
        |> OidcIdp.call(OidcIdp.init([]))

      assert c2.status == 409

      c3 =
        conn(:get, "/common/oauth2/v2.0/logout?" <> URI.encode_query(%{"post_logout_redirect_uri" => post_logout}))
        |> fetch_query_params()
        |> OidcIdp.call(OidcIdp.init([]))

      assert c3.status == 302
      assert get_resp_header(c3, "location") == [post_logout]
    end
  end

  describe "Service Bus $cbs JWT verification" do
    test "unsigned JWT returns 401 and real IMDS JWT returns 200" do
      {:ok, cbs} = CbsRouter.start_link(name: :"cbs_parity_#{System.unique_integer([:positive])}")

      unsigned_jwt =
        Base.url_encode64(~s({"alg":"none","typ":"JWT"}), padding: false) <>
          "." <>
          Base.url_encode64(~s({"aud":"https://servicebus.azure.net","exp":4102444800}), padding: false) <>
          "."

      assert {:error, {401, "UNAUTHORIZED"}} =
               CbsRouter.put_token(cbs, %{
                 operation: "put-token",
                 type: "jwt",
                 name: "sb://127.0.0.1:5672/q1",
                 token: unsigned_jwt
               })

      imds_conn =
        conn(:get, "/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https://servicebus.azure.net")
        |> put_req_header("metadata", "true")
        |> ArmRouter.call(ArmRouter.init([]))

      assert imds_conn.status == 200
      %{"access_token" => signed_jwt} = Jason.decode!(imds_conn.resp_body)

      assert {:ok, {200, _}} =
               CbsRouter.put_token(cbs, %{
                 operation: "put-token",
                 type: "jwt",
                 name: "sb://127.0.0.1:5672/q1",
                 token: signed_jwt
               })
    end
  end

  describe "Graph v1.0 parity on ARM/Graph router under :enforce mode" do
    setup do
      prev = Application.get_env(:smalt, :auth_mode)
      Application.put_env(:smalt, :auth_mode, :enforce)

      on_exit(fn ->
        if prev == nil,
          do: Application.delete_env(:smalt, :auth_mode),
          else: Application.put_env(:smalt, :auth_mode, prev)
      end)

      imds =
        conn(:get, "/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https://graph.microsoft.com")
        |> put_req_header("metadata", "true")
        |> ArmRouter.call(ArmRouter.init([]))

      assert imds.status == 200
      %{"access_token" => token} = Jason.decode!(imds.resp_body)
      {:ok, token: token}
    end

    test "users, users/delta, getMemberObjects, invitations, $batch, and PIM work", %{token: token} do
      # GET /v1.0/users
      c1 =
        conn(:get, "/v1.0/users?$top=1")
        |> put_req_header("authorization", "Bearer #{token}")
        |> ArmRouter.call(ArmRouter.init([]))

      assert c1.status == 200
      %{"value" => [u1]} = Jason.decode!(c1.resp_body)
      assert u1["id"] == "smalt-user"

      # GET /v1.0/users/delta
      c2 =
        conn(:get, "/v1.0/users/delta?$select=id,userPrincipalName")
        |> put_req_header("authorization", "Bearer #{token}")
        |> ArmRouter.call(ArmRouter.init([]))

      assert c2.status == 200
      delta = Jason.decode!(c2.resp_body)
      assert is_list(delta["value"])
      assert is_binary(delta["@odata.deltaLink"])

      # POST /v1.0/users/:id/getMemberObjects
      c3 =
        conn(:post, "/v1.0/users/smalt-user/getMemberObjects", Jason.encode!(%{securityEnabledOnly: true}))
        |> put_req_header("authorization", "Bearer #{token}")
        |> put_req_header("content-type", "application/json")
        |> ArmRouter.call(ArmRouter.init([]))

      assert c3.status == 200
      assert is_list(Jason.decode!(c3.resp_body)["value"])

      # POST /v1.0/invitations + GET /v1.0/users/:guestId + $filter=userType eq 'Guest'
      email = "guest-#{System.unique_integer([:positive])}@example.com"

      c4 =
        conn(
          :post,
          "/v1.0/invitations",
          Jason.encode!(%{
            invitedUserEmailAddress: email,
            inviteRedirectUrl: "https://app.example.com/"
          })
        )
        |> put_req_header("authorization", "Bearer #{token}")
        |> put_req_header("content-type", "application/json")
        |> ArmRouter.call(ArmRouter.init([]))

      assert c4.status == 201
      inv = Jason.decode!(c4.resp_body)
      guest_id = inv["invitedUser"]["id"]
      assert inv["status"] == "PendingAcceptance"
      assert is_binary(guest_id)

      c5 =
        conn(:get, "/v1.0/users/#{guest_id}")
        |> put_req_header("authorization", "Bearer #{token}")
        |> ArmRouter.call(ArmRouter.init([]))

      assert c5.status == 200
      guest = Jason.decode!(c5.resp_body)
      assert guest["userType"] == "Guest"
      assert String.contains?(String.downcase(guest["userPrincipalName"]), "#ext#")

      c6 =
        conn(:get, "/v1.0/users?" <> URI.encode_query(%{"$filter" => "userType eq 'Guest'"}))
        |> put_req_header("authorization", "Bearer #{token}")
        |> ArmRouter.call(ArmRouter.init([]))

      assert c6.status == 200
      guests = Jason.decode!(c6.resp_body)["value"]
      assert Enum.any?(guests, &(&1["id"] == guest_id))

      # POST /v1.0/$batch
      reqs = Enum.map(0..19, fn i -> %{"id" => Integer.to_string(i), "method" => "GET", "url" => "/users?$top=1"} end)

      c7 =
        conn(:post, "/v1.0/$batch", Jason.encode!(%{requests: reqs}))
        |> put_req_header("authorization", "Bearer #{token}")
        |> put_req_header("content-type", "application/json")
        |> ArmRouter.call(ArmRouter.init([]))

      assert c7.status == 200
      assert length(Jason.decode!(c7.resp_body)["responses"]) == 20

      # GET /v1.0/roleManagement/directory/roleAssignmentScheduleInstances
      c8 =
        conn(:get, "/v1.0/roleManagement/directory/roleAssignmentScheduleInstances?$top=1")
        |> put_req_header("authorization", "Bearer #{token}")
        |> ArmRouter.call(ArmRouter.init([]))

      assert c8.status == 200
      assert is_list(Jason.decode!(c8.resp_body)["value"])

      # GET /v1.0/roleManagement/directory/roleEligibilityScheduleInstances
      c9 =
        conn(:get, "/v1.0/roleManagement/directory/roleEligibilityScheduleInstances?$top=1")
        |> put_req_header("authorization", "Bearer #{token}")
        |> ArmRouter.call(ArmRouter.init([]))

      assert c9.status == 200
      assert is_list(Jason.decode!(c9.resp_body)["value"])
    end
  end

  describe "Event Grid BlobCreated loopback webhook delivery" do
    test "delivers Microsoft.Storage.BlobCreated to a loopback webhook" do
      parent = self()

      hook_plug = fn conn, _opts ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(parent, {:webhook_received, Jason.decode!(body)})
        Plug.Conn.send_resp(conn, 200, "ok")
      end

      port = 54_100 + :rand.uniform(500)
      {:ok, hook_pid} = Bandit.start_link(plug: hook_plug, scheme: :http, port: port, ip: {127, 0, 0, 1})
      on_exit(fn -> Process.exit(hook_pid, :normal) end)

      sub = "00000000-0000-0000-0000-000000000000"
      rg = "smalt"
      topic = "egtest-#{System.unique_integer([:positive])}"
      account = "athenaeg#{System.unique_integer([:positive])}"
      topic_path = "/subscriptions/#{sub}/resourceGroups/#{rg}/providers/Microsoft.EventGrid/systemTopics/#{topic}"

      t_conn =
        conn(
          :put,
          "#{topic_path}?api-version=2022-06-15",
          Jason.encode!(%{
            location: "global",
            properties: %{
              source: "/subscriptions/#{sub}/resourceGroups/#{rg}/providers/Microsoft.Storage/storageAccounts/#{account}",
              topicType: "Microsoft.Storage.StorageAccounts"
            }
          })
        )
        |> put_req_header("content-type", "application/json")
        |> ArmRouter.call(ArmRouter.init([]))

      assert t_conn.status in [200, 201]

      s_conn =
        conn(
          :put,
          "#{topic_path}/eventSubscriptions/w18?api-version=2022-06-15",
          Jason.encode!(%{
            properties: %{
              destination: %{endpointType: "WebHook", properties: %{endpointUrl: "http://127.0.0.1:#{port}/hook"}},
              filter: %{includedEventTypes: ["Microsoft.Storage.BlobCreated"]},
              eventDeliverySchema: "CloudEventSchemaV1_0"
            }
          })
        )
        |> put_req_header("content-type", "application/json")
        |> ArmRouter.call(ArmRouter.init([]))

      assert s_conn.status in [200, 201]

      :ok = BlobNotifier.deliver_blob_created(account, "cases", "scan/doc.pdf", %{content_length: 8})

      assert_receive {:webhook_received, [evt]}, 3000
      assert evt["type"] == "Microsoft.Storage.BlobCreated"
      assert evt["subject"] == "/blobServices/default/containers/cases/blobs/scan/doc.pdf"
      assert evt["data"]["blobType"] == "BlockBlob"
    end
  end
end
