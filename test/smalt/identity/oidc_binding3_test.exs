defmodule Smalt.Identity.OidcBinding3Test do
  use ExUnit.Case, async: true

  import Plug.Test
  import Plug.Conn

  alias Smalt.Identity.{OidcCodeStore, OidcIdp}

  @token_path "/organizations/oauth2/v2.0/token"
  @challenge "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"

  defp call(conn), do: OidcIdp.call(conn, OidcIdp.init([]))

  defp uniq(prefix), do: prefix <> Integer.to_string(System.unique_integer([:positive]))

  defp basic(id), do: "Basic " <> Base.encode64(id <> ":secret")

  defp seed(attrs) do
    code = uniq("b3-code-")
    :ok = OidcCodeStore.insert(code, Map.merge(%{"sub" => "u1", "tenant" => "organizations"}, attrs))
    code
  end

  defp redeem(code, body, basic_id \\ nil) do
    conn =
      conn(:post, @token_path, Map.merge(%{"grant_type" => "authorization_code", "code" => code}, body))

    conn = if basic_id, do: put_req_header(conn, "authorization", basic(basic_id)), else: conn
    call(conn)
  end

  defp refresh(rt, body, basic_id \\ nil) do
    conn = conn(:post, @token_path, Map.merge(%{"grant_type" => "refresh_token", "refresh_token" => rt}, body))
    conn = if basic_id, do: put_req_header(conn, "authorization", basic(basic_id)), else: conn
    call(conn)
  end

  defp aud(conn) do
    [_, payload, _] = conn.resp_body |> Jason.decode!() |> Map.fetch!("id_token") |> String.split(".")
    payload |> Base.url_decode64!(padding: false) |> Jason.decode!() |> Map.fetch!("aud")
  end

  defp error_of(conn), do: Jason.decode!(conn.resp_body)["error"]

  describe "code grant client binding" do
    test "body/Basic conflict on an unbound code is refused, not minted" do
      conn = redeem(seed(%{}), %{"client_id" => "a"}, "b")
      assert conn.status == 400
      assert error_of(conn) == "invalid_client"
    end

    test "body/Basic conflict on a bound code is refused" do
      conn = redeem(seed(%{"client_id" => "a"}), %{"client_id" => "a"}, "b")
      assert conn.status == 400
      assert error_of(conn) == "invalid_client"
    end

    test "unbound code with no client is refused, never aud:null" do
      conn = redeem(seed(%{}), %{})
      assert conn.status == 400
      assert error_of(conn) == "invalid_client"
    end

    test "positive: unbound code with a presented client mints aud = that client" do
      conn = redeem(seed(%{}), %{"client_id" => "cx"})
      assert conn.status == 200
      assert aud(conn) == "cx"
    end

    test "positive: Basic alone redeems a bound code" do
      conn = redeem(seed(%{"client_id" => "cb"}), %{}, "cb")
      assert conn.status == 200
      assert aud(conn) == "cb"
    end
  end

  describe "refresh client binding" do
    defp bound_refresh_token(client) do
      conn = redeem(seed(%{"client_id" => client}), %{"client_id" => client})
      assert conn.status == 200
      Jason.decode!(conn.resp_body)["refresh_token"]
    end

    test "omission is refused for a bound family" do
      rt = bound_refresh_token("rc1")
      conn = refresh(rt, %{})
      assert conn.status == 400
      assert error_of(conn) == "invalid_client"
    end

    test "body/Basic conflict is refused" do
      rt = bound_refresh_token("rc2")
      conn = refresh(rt, %{"client_id" => "rc2"}, "other")
      assert conn.status == 400
      assert error_of(conn) == "invalid_client"
    end

    test "wrong Basic client is refused" do
      rt = bound_refresh_token("rc3")
      conn = refresh(rt, %{}, "other")
      assert conn.status == 400
      assert error_of(conn) == "invalid_client"
    end

    test "positive: Basic header alone refreshes a bound family" do
      rt = bound_refresh_token("rc4")
      conn = refresh(rt, %{}, "rc4")
      assert conn.status == 200
      assert aud(conn) == "rc4"
    end

    test "positive: body client_id refreshes a bound family" do
      rt = bound_refresh_token("rc5")
      conn = refresh(rt, %{"client_id" => "rc5"})
      assert conn.status == 200
      assert aud(conn) == "rc5"
    end
  end

  describe "authorize non-scalar params" do
    defp params(overrides) do
      Map.merge(
        %{
          "client_id" => "c1",
          "redirect_uri" => "http://127.0.0.1:9999/cb",
          "response_type" => "code",
          "scope" => "openid",
          "code_challenge" => @challenge,
          "code_challenge_method" => "S256"
        },
        overrides
      )
    end

    test "GET with a list-valued param is a 400, not a 500" do
      conn = conn(:get, "/organizations/authorize", params(%{"extra" => ["x"]})) |> call()
      assert conn.status == 400
      assert error_of(conn) == "invalid_request"
    end

    test "POST with a map-valued param is a 400" do
      conn = conn(:post, "/organizations/authorize", params(%{"extra" => %{"k" => "v"}})) |> call()
      assert conn.status == 400
      assert error_of(conn) == "invalid_request"
    end

    test "positive: all-scalar GET renders the consent form" do
      conn = conn(:get, "/organizations/authorize", params(%{})) |> call()
      assert conn.status == 200
      assert conn.resp_body =~ "<form"
    end
  end
end
