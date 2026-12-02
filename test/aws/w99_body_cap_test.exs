defmodule Smalt.AWS.W99BodyCapTest do
  use ExUnit.Case, async: true
  import Plug.Test
  import Plug.Conn

  @moduledoc false

  defp auth(service),
    do: "AWS4-HMAC-SHA256 Credential=AKIDTEST/20260101/us-east-1/#{service}/aws4_request, SignedHeaders=host, Signature=00"

  defp post(mod, opts, service, body, headers \\ [], method \\ "POST", path \\ "/") do
    method
    |> conn(path, body)
    |> put_req_header("authorization", auth(service))
    |> then(fn c -> Enum.reduce(headers, c, fn {k, v}, c -> put_req_header(c, k, v) end) end)
    |> mod.call(mod.init(opts ++ [verify: false]))
  end

  test "SNS: oversize -> 413 EntityTooLarge-style XML, no topic created; small body unchanged" do
    name = :"w99_sns_#{System.unique_integer([:positive])}"
    start_supervised!({Smalt.AWS.SNS, name: name})
    m = Smalt.AWS.SNS.Router
    o = [server: name, creds: %{}]

    big = URI.encode_query(%{"Action" => "CreateTopic", "Name" => "t", "Pad" => String.duplicate("a", 1_000_001)})
    r = post(m, o, "sns", big)
    assert r.status == 413
    assert r.resp_body =~ "<Code>RequestEntityTooLarge</Code>"

    r = post(m, o, "sns", "Action=ListTopics")
    assert r.status == 200
    refute r.resp_body =~ "<member>"

    assert post(m, o, "sns", "Action=CreateTopic&Name=t").status == 200
  end

  test "SecretsManager: oversize -> 413 JSON __type; no secret created; small body unchanged" do
    name = :"w99_sm_#{System.unique_integer([:positive])}"
    start_supervised!({Smalt.AWS.SecretsManager, name: name})
    m = Smalt.AWS.SecretsManager.Router
    o = [server: name, creds: %{}]
    h = [{"x-amz-target", "secretsmanager.CreateSecret"}]

    big = Jason.encode!(%{"Name" => "s", "SecretString" => String.duplicate("a", 1_000_001)})
    r = post(m, o, "secretsmanager", big, h)
    assert r.status == 413
    assert %{"__type" => "RequestEntityTooLargeException"} = Jason.decode!(r.resp_body)

    r = post(m, o, "secretsmanager", "{}", [{"x-amz-target", "secretsmanager.ListSecrets"}])
    assert r.status == 200
    assert Jason.decode!(r.resp_body)["SecretList"] in [[], nil]

    assert post(m, o, "secretsmanager", ~s({"Name":"s","SecretString":"v"}), h).status == 200
  end

  test "S3: oversize (64 MB cap) -> 413 EntityTooLarge XML, no bucket created; small PUT unchanged" do
    name = :"w99_s3_#{System.unique_integer([:positive])}"
    start_supervised!({Smalt.AWS.S3.Server, name: name})
    m = Smalt.AWS.S3.Router
    o = [server: name, creds: %{}]

    r = post(m, o, "s3", :binary.copy("a", 64_000_001), [], "PUT", "/bkt")
    assert r.status == 413
    assert r.resp_body =~ "<Code>EntityTooLarge</Code>"

    assert post(m, o, "s3", "", [], "HEAD", "/bkt").status == 404
    assert post(m, o, "s3", "", [], "PUT", "/bkt").status == 200
    assert post(m, o, "s3", "", [], "HEAD", "/bkt").status == 200
  end

  test "DynamoDB: oversize -> 413 RequestEntityTooLargeException JSON; small body unchanged" do
    m = Smalt.AWS.DynamoDB.Router
    h = [{"x-amz-target", "DynamoDB_20120810.ListTables"}]

    r = post(m, [creds: %{}], "dynamodb", :binary.copy("a", 16_000_001), h)
    assert r.status == 413
    assert %{"__type" => "RequestEntityTooLargeException"} = Jason.decode!(r.resp_body)

    r = post(m, [creds: %{}], "dynamodb", "{}", h)
    assert r.status == 200
  end

  test "AwsMl: oversize -> 413 JSON; small body routes normally" do
    m = Smalt.H06.AwsMl.Router
    h = [{"x-amz-target", "Textract.Nope"}]

    r = post(m, [creds: %{}], "textract", :binary.copy("a", 16_000_001), h)
    assert r.status == 413
    assert %{"__type" => "RequestEntityTooLargeException"} = Jason.decode!(r.resp_body)

    assert post(m, [creds: %{}], "textract", "{}", h).status != 413
  end

  test "Treasury: oversize pain001 -> 413; small body unchanged" do
    r =
      conn(:post, "/h08/nacha/validate", :binary.copy("a", 8_000_001))
      |> Smalt.H08.TreasuryRouter.call(Smalt.H08.TreasuryRouter.init([]))

    assert r.status == 413
    assert %{"type" => "payload_too_large"} = Jason.decode!(r.resp_body)

    r =
      conn(:post, "/h08/nacha/validate", "x")
      |> Smalt.H08.TreasuryRouter.call(Smalt.H08.TreasuryRouter.init([]))

    assert r.status == 200
  end
end
