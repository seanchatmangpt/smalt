defmodule Smalt.Egress.W98BodyCapTest do
  # W98: routers that matched `{:ok, body, conn} = read_body(conn)` crashed on
  # :more/:error. Oversize bodies must answer typed 413 with no side effect;
  # small bodies are unchanged.
  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn

  alias Smalt.Egress.Sqs.SqsRoutes
  alias Smalt.Webhooks.Plug, as: WebhookPlug

  @sqs_cap 4 * 1024 * 1024
  @hook_cap 8 * 1024 * 1024

  defp sqs_post(body) do
    conn(:post, "/", body)
    |> put_req_header("authorization", "AWS4-HMAC-SHA256 Credential=x")
    |> put_req_header("content-type", "application/x-www-form-urlencoded")

    # Plug 1.20 reserves "host"; sqs_routes.ex host_header/1 falls back
    # to "localhost" when the header is absent.
  end

  describe "SQS routes" do
    test "oversize body answers AWS-shaped 413 and creates no queue" do
      name = "w98q#{System.unique_integer([:positive])}"

      body =
        "Action=CreateQueue&QueueName=#{name}&Version=2012-11-05&pad=" <>
          String.duplicate("a", @sqs_cap)

      conn = SqsRoutes.call(sqs_post(body), verify: false)

      assert conn.status == 413
      assert conn.resp_body =~ "RequestEntityTooLarge"
      assert conn.resp_body =~ "<ErrorResponse" or conn.resp_body =~ "<Error"

      list = SqsRoutes.call(sqs_post("Action=ListQueues&Version=2012-11-05"), verify: false)
      refute list.resp_body =~ name
    end

    test "small body is handled normally (control)" do
      conn = SqsRoutes.call(sqs_post("Action=ListQueues&Version=2012-11-05"), verify: false)
      assert conn.status == 200
    end
  end

  describe "Webhooks.Plug" do
    test "oversize unparsed body is refused 413, never signature-checked" do
      conn =
        conn(:post, "/hook", String.duplicate("a", @hook_cap + 1))
        |> WebhookPlug.call(secret: "s3cret")

      assert conn.status == 413
      assert conn.halted
      assert conn.resp_body =~ "webhook_body_too_large"
    end

    test "small body without signature still answers 400 (control)" do
      conn = conn(:post, "/hook", "{}") |> WebhookPlug.call(secret: "s3cret")
      assert conn.status == 400
      assert conn.resp_body =~ "webhook_signature_invalid"
    end
  end
end
