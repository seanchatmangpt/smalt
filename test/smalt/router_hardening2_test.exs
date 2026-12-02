defmodule Smalt.RouterHardening2Test do
  @moduledoc """
  Hardening2 for the 8443 egress router and the 9443 ARM gateway router:
  nosniff on every response, typed 405 on wrong methods, typed 415 on a wrong
  content-type for JSON body routes, and error bodies free of inspect/exception
  text. Real Plug.Test against the real routers (no doubles).
  """
  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn

  alias Smalt.ArmGateway.Router, as: Arm
  alias Smalt.EgressRouter, as: Egress

  defp egress(conn), do: Egress.call(conn, [])
  defp arm(conn), do: Arm.call(conn, Arm.init([]))

  defp nosniff?(conn), do: get_resp_header(conn, "x-content-type-options") == ["nosniff"]

  defp leak_free?(body) do
    not (body =~ "%{" or body =~ "Elixir." or body =~ "** (" or body =~ "{:error" or
           body =~ "#PID" or body =~ "stacktrace")
  end

  describe "egress nosniff" do
    test "stamped on 200, 404, 405 and 415 responses" do
      conns = [
        egress(conn(:get, "/app/transactions")),
        egress(conn(:get, "/dbs/none/colls/none/docs/none/extra/segments/here")),
        egress(conn(:delete, "/app/transactions")),
        egress(
          conn(:post, "/attest/sgx", "x")
          |> put_req_header("content-type", "text/plain")
        )
      ]

      for c <- conns, do: assert(nosniff?(c), "missing nosniff on status #{c.status}")
    end
  end

  describe "egress 405" do
    test "wrong method on POST-only attest route" do
      c = egress(conn(:get, "/attest/sgx"))
      assert c.status == 405
      assert get_resp_header(c, "allow") == ["POST"]
      assert Jason.decode!(c.resp_body)["error"]["code"] == "MethodNotAllowed"
      assert leak_free?(c.resp_body)
    end

    test "wrong method on GET/POST ledger collection and Cosmos db list" do
      for {method, path} <- [{:delete, "/app/transactions"}, {:put, "/dbs"}, {:patch, "/dbs"}] do
        c = egress(conn(method, path, ""))
        assert c.status == 405
        assert get_resp_header(c, "allow") == ["GET, POST"]
      end
    end

    test "wrong method on POST-only query and ingest routes" do
      for path <- [
            "/v1/workspaces/w1/query",
            "/providers/Microsoft.ResourceGraph/resources",
            "/dataCollectionRules/d1/streams/s1"
          ] do
        c = egress(conn(:get, path))
        assert c.status == 405, "#{path} answered #{c.status}"
        assert get_resp_header(c, "allow") == ["POST"]
      end
    end

    test "correct methods are not shadowed" do
      assert egress(conn(:get, "/app/transactions")).status == 200
    end
  end

  describe "egress 415" do
    test "non-JSON content-type on JSON body routes" do
      for path <- ["/attest/sgx", "/app/transactions", "/dbs", "/v1/workspaces/w1/query"] do
        c =
          conn(:post, path, "hello")
          |> put_req_header("content-type", "text/plain")
          |> egress()

        assert c.status == 415, "#{path} answered #{c.status}"
        assert Jason.decode!(c.resp_body)["error"]["code"] == "UnsupportedMediaType"
        assert leak_free?(c.resp_body)
      end
    end

    test "form-encoded body on JSON route is refused" do
      c =
        conn(:post, "/dbs", "id=x")
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> egress()

      assert c.status == 415
    end

    test "JSON content-type still reaches the handler" do
      c =
        conn(:post, "/app/transactions", Jason.encode!(%{"contents" => %{"h2" => 1}}))
        |> put_req_header("content-type", "application/json")
        |> egress()

      assert c.status in [201, 503]
    end
  end

  describe "egress error bodies" do
    test "typed 404 catch-all carries no inspect text" do
      c = egress(conn(:get, "/definitely/not/a/route/at/all/x/y/z"))
      assert leak_free?(c.resp_body)
    end

    test "invalid-body 400 is the static typed envelope" do
      c =
        conn(:post, "/app/transactions", Jason.encode!([1, 2]))
        |> put_req_header("content-type", "application/json")
        |> egress()

      assert c.status == 400
      assert Jason.decode!(c.resp_body) == %{"error" => %{"code" => "InvalidBody"}}
    end
  end

  describe "arm gateway" do
    test "nosniff on 404 and 405" do
      for c <- [arm(conn(:get, "/nope-route-xyz")), arm(conn(:get, "/oauth2/v2.0/token"))] do
        assert nosniff?(c), "missing nosniff on status #{c.status}"
      end
    end

    test "405 with Allow on the STS token endpoint for non-POST methods" do
      for {method, path} <- [
            {:get, "/oauth2/v2.0/token"},
            {:delete, "/oauth2/v2.0/token"},
            {:put, "/tenant-one/oauth2/v2.0/token"},
            {:patch, "/tenant-one/oauth2/v2.0/token"}
          ] do
        c = arm(conn(method, path, ""))
        assert c.status == 405, "#{method} #{path} answered #{c.status}"
        assert get_resp_header(c, "allow") == ["POST"]
        assert Jason.decode!(c.resp_body)["error"]["code"] == "MethodNotAllowed"
        assert leak_free?(c.resp_body)
      end
    end

    test "404 envelope is typed and leak-free" do
      c = arm(conn(:get, "/nope-route-xyz"))
      assert c.status in [401, 404]
      assert leak_free?(c.resp_body)
    end
  end
end
