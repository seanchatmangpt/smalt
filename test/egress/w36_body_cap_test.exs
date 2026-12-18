defmodule Smalt.Egress.W36BodyCapTest do
  # W36 capped body reads: read_body(length: 8_000_000) returning {:more, ..}
  # must be refused (413 on cosmos authz POSTs, refusal on egress router paths),
  # with no state change.
  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn

  alias Smalt.CosmosAuthzPlug
  alias Smalt.DataPlane.CosmosAuthz
  alias Smalt.EgressRouter
  alias Smalt.GCP.Identity

  @cap 8_000_000

  defp oversize, do: String.duplicate("a", @cap + 1)
  defp uniq, do: "w36#{System.unique_integer([:positive])}"

  defp post(path, raw) do
    conn(:post, path, raw)
    |> put_req_header("content-type", "application/json")
  end

  describe "CosmosAuthzPlug oversize bodies" do
    test "POST users with oversize body answers 413 and creates no user" do
      db = uniq()
      before = CosmosAuthz.list_users(db)

      conn = CosmosAuthzPlug.call(post("/dbs/#{db}/users", oversize()), [])

      assert conn.status == 413
      assert %{"code" => "RequestEntityTooLarge"} = Jason.decode!(conn.resp_body)
      assert CosmosAuthz.list_users(db) == before
    end

    test "POST users within the cap still creates the user (control)" do
      db = uniq()
      id = "u-#{uniq()}"

      conn = CosmosAuthzPlug.call(post("/dbs/#{db}/users", Jason.encode!(%{"id" => id})), [])

      assert conn.status == 201
      assert {:ok, 200, %{"id" => ^id}} = CosmosAuthz.get_user(db, id)
    end

    test "POST permissions with oversize body answers 413 and creates no permission" do
      db = uniq()
      user = "u-#{uniq()}"
      assert {:ok, 201, _} = CosmosAuthz.create_user(db, user)
      before = CosmosAuthz.list_permissions(db, user)

      conn =
        CosmosAuthzPlug.call(post("/dbs/#{db}/users/#{user}/permissions", oversize()), [])

      assert conn.status == 413
      assert CosmosAuthz.list_permissions(db, user) == before
    end
  end

  describe "EgressRouter oversize bodies" do
    test "read_raw_body/1 refuses an oversize body and reads one within the cap" do
      assert :error = EgressRouter.read_raw_body(post("/x", oversize()))
      assert {:ok, "{\"a\":1}"} = EgressRouter.read_raw_body(post("/x", ~s({"a":1})))
    end

    test "normalize_list_body/1 refuses an oversize body" do
      assert {:error, :invalid_body} = EgressRouter.normalize_list_body(post("/x", oversize()))
      assert {:ok, [%{"a" => 1}]} = EgressRouter.normalize_list_body(post("/x", ~s({"a":1})))
    end

    test "cloud tasks create-queue with oversize body answers the typed 413 (no queue)" do
      tok =
        Identity.mint(
          "tester@smalt-local.iam.gserviceaccount.com",
          "https://www.googleapis.com/auth/cloud-platform"
        ).access_token

      proj = uniq()

      # The oversize body never reaches the queue handler: gcp_json_body
      # fails closed with the typed 413 PAYLOAD_TOO_LARGE envelope
      # (with_gcp_json_body/gcp_json_body, lib/smalt/egress_router.ex:655-694),
      # so no queue name is ever read and no queue is created.
      conn =
        conn(:post, "/v2/projects/#{proj}/locations/us-central1/queues", oversize())
        |> Map.put(:host, "cloudtasks.googleapis.com")
        |> put_req_header("content-type", "application/json")
        |> put_req_header("authorization", "Bearer " <> tok)

      conn = EgressRouter.call(conn, EgressRouter.init([]))

      assert conn.status == 413
    end
  end

  # UNEXERCISED here (see receipt): KinesisRoutes re_sign_and_compare/5 and
  # SqsActions.handle_result/2 are private and sit behind SigV4 + live queue
  # state; a non-binary signature/handle cannot be injected over HTTP without
  # a signed request builder, and no public entry point exists.
end
