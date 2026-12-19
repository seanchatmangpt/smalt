defmodule Smalt.AWS.SNS do
  @moduledoc """
  SNS core (AS3): topics, subscriptions, publish fan-out into the real SQS
  queues (`Smalt.Egress.Sqs.SqsActions`, same engine as AMQP/SB). Endpoint of
  an `sqs` subscription is a queue ARN `arn:aws:sqs:REGION:000000000000:name`.
  Filter policy subset (MessageAttributes scope): exact string match, `prefix`,
  `anything-but`, `exists`. `RawMessageDelivery=true` delivers the bare body,
  else the SNS JSON envelope.
  """
  use Agent
  require Logger
  alias Smalt.Egress.Sqs.SqsActions

  @acct "000000000000"

  def start_link(opts) do
    Agent.start_link(fn -> %{topics: %{}, subs: %{}} end, name: Keyword.get(opts, :name, __MODULE__))
  end

  def child_spec(opts), do: %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}}

  def topic_arn(region, name), do: "arn:aws:sns:#{region}:#{@acct}:#{name}"

  def create_topic(s, region, name) do
    if is_binary(name) and Regex.match?(~r/^[A-Za-z0-9_-]{1,256}$/, name) do
      arn = topic_arn(region, name)
      Agent.update(s, fn st -> %{st | topics: Map.put_new(st.topics, arn, %{name: name, attrs: %{}}) } end)
      {:ok, arn}
    else
      {:error, "InvalidParameter", "Invalid parameter: Topic Name"}
    end
  end

  def delete_topic(s, arn) do
    Agent.update(s, fn st ->
      %{st | topics: Map.delete(st.topics, arn), subs: Map.reject(st.subs, fn {_, v} -> v.topic == arn end)}
    end)
  end

  def list_topics(s), do: Agent.get(s, fn st -> st.topics |> Map.keys() |> Enum.sort() end)

  def subscribe(s, topic, protocol, endpoint, attrs \\ %{}) do
    Agent.get_and_update(s, fn st ->
      cond do
        not Map.has_key?(st.topics, topic) -> {{:error, "NotFound", "Topic does not exist"}, st}
        protocol not in ["sqs"] -> {{:error, "InvalidParameter", "Invalid parameter: Protocol (supported: sqs)"}, st}
        sqs_name(endpoint) == :error -> {{:error, "InvalidParameter", "Invalid parameter: SQS endpoint ARN"}, st}
        true ->
          dup = Enum.find(st.subs, fn {_, v} -> v.topic == topic and v.endpoint == endpoint end)
          case dup do
            {arn, _} -> {{:ok, arn}, st}
            nil ->
              arn = topic <> ":" <> uuid()
              sub = %{topic: topic, protocol: protocol, endpoint: endpoint, attrs: attrs}
              {{:ok, arn}, %{st | subs: Map.put(st.subs, arn, sub)}}
          end
      end
    end)
  end

  def unsubscribe(s, arn), do: Agent.update(s, fn st -> %{st | subs: Map.delete(st.subs, arn)} end)

  def set_subscription_attribute(s, arn, name, value) do
    Agent.get_and_update(s, fn st ->
      case st.subs do
        %{^arn => sub} -> {:ok, %{st | subs: Map.put(st.subs, arn, %{sub | attrs: Map.put(sub.attrs, name, value)})}}
        _ -> {{:error, "NotFound", "Subscription does not exist"}, st}
      end
    end)
  end

  def get_subscription_attributes(s, arn) do
    Agent.get(s, fn st ->
      case st.subs do
        %{^arn => v} ->
          {:ok, Map.merge(v.attrs, %{"SubscriptionArn" => arn, "TopicArn" => v.topic, "Protocol" => v.protocol, "Endpoint" => v.endpoint})}
        _ -> {:error, "NotFound", "Subscription does not exist"}
      end
    end)
  end

  def list_subscriptions(s, topic \\ nil) do
    Agent.get(s, fn st ->
      for {arn, v} <- st.subs, topic in [nil, v.topic], do: Map.put(v, :arn, arn)
    end)
  end

  @doc "Publish; msg_attrs is %{name => %{type, value}}. Returns {:ok, message_id}."
  def publish(s, region, topic, message, msg_attrs \\ %{}, subject \\ nil) do
    cond do
      not is_binary(message) ->
        {:error, "InvalidParameter", "Invalid parameter: Message"}

      true ->
        msg_attrs = if is_map(msg_attrs), do: msg_attrs, else: %{}
        st = Agent.get(s, & &1)

        if Map.has_key?(st.topics, topic) do
          id = uuid()

          for {sub_arn, sub} <- st.subs, sub.topic == topic, matches?(sub.attrs["FilterPolicy"], msg_attrs) do
            try do
              deliver(sub_arn, sub, region, id, message, msg_attrs, subject)
            rescue
              e ->
                Logger.warning("SNS fan-out delivery failed for #{sub_arn}: #{e.__struct__}")
            catch
              kind, reason ->
                Logger.warning("SNS fan-out delivery failed for #{sub_arn}: #{kind} #{Smalt.SafeLog.reason_class(reason)}")
            end
          end

          {:ok, id}
        else
          {:error, "NotFound", "Topic does not exist"}
        end
    end
  end

  defp deliver(sub_arn, sub, region, id, message, msg_attrs, subject) do
    body =
      if sub.attrs["RawMessageDelivery"] == "true" do
        message
      else
        env = %{
          "Type" => "Notification", "MessageId" => id, "TopicArn" => sub.topic, "Message" => message,
          "Timestamp" => DateTime.utc_now() |> DateTime.to_iso8601(), "SignatureVersion" => "1",
          "UnsubscribeURL" => "http://localhost/?Action=Unsubscribe&SubscriptionArn=" <> sub_arn,
          "MessageAttributes" => Map.new(msg_attrs, fn {k, %{type: t, value: v}} -> {k, %{"Type" => t, "Value" => v}} end)
        }
        env = if subject, do: Map.put(env, "Subject", subject), else: env
        Jason.encode!(env)
      end

    _ = region

    case sqs_name(sub.endpoint) do
      :error ->
        Logger.warning("SNS fan-out skipped invalid SQS endpoint for #{sub_arn}")
        :error

      queue_name ->
        SqsActions.send_message("localhost", %{"QueueUrl" => "http://localhost/#{@acct}/" <> queue_name, "MessageBody" => body})
    end
  end

  def sqs_name("arn:aws:sqs:" <> rest) do
    case String.split(rest, ":") do
      [_region, _acct, name] when name != "" -> name
      _ -> :error
    end
  end

  def sqs_name(_), do: :error

  # -- filter policy ---------------------------------------------------------------

  def matches?(nil, _), do: true
  def matches?(policy, attrs) when is_binary(policy) do
    case Jason.decode(policy) do
      {:ok, p} when is_map(p) -> matches?(p, attrs)
      _ -> false
    end
  end

  def matches?(policy, attrs) when is_map(policy) do
    Enum.all?(policy, fn {key, rules} ->
      v = case attrs do
        %{^key => %{value: v}} -> v
        _ -> nil
      end
      Enum.any?(List.wrap(rules), &rule?(&1, v))
    end)
  end

  defp rule?(%{"exists" => true}, v), do: v != nil
  defp rule?(%{"exists" => false}, v), do: v == nil
  defp rule?(_, nil), do: false
  defp rule?(%{"prefix" => p}, v) when is_binary(p) and is_binary(v), do: String.starts_with?(v, p)
  defp rule?(%{"anything-but" => x}, v), do: v not in List.wrap(x)
  defp rule?(x, v) when is_binary(x), do: x == v
  defp rule?(_, _), do: false

  defp uuid do
    <<a::32, b::16, c::16, d::16, e::48>> = :crypto.strong_rand_bytes(16)
    :io_lib.format("~8.16.0b-~4.16.0b-4~3.16.0b-~4.16.0b-~12.16.0b", [a, b, Bitwise.band(c, 0x0FFF), Bitwise.bor(Bitwise.band(d, 0x3FFF), 0x8000), e]) |> IO.iodata_to_binary()
  end
end

defmodule Smalt.AWS.SNS.Router do
  @moduledoc """
  SNS query-protocol wire face (AS3). Plug; opts: `server:` (SNS agent name),
  `creds:`, `verify:` (default true). Claims only SigV4 scope service `sns`.
  MOUNT (coordinator, egress_router.ex): `plug(Smalt.AWS.SNS.Router, server: Smalt.AWS.SNS.Default, creds: ...)`.
  """
  @behaviour Plug
  import Plug.Conn
  alias Smalt.AWS.{SigV4, SNS}
  alias Smalt.Egress.Sqs.SqsQuery

  def init(o), do: o

  def call(conn, opts) do
    case get_req_header(conn, "authorization") do
      ["AWS4-HMAC-SHA256" <> _ = a] ->
        case SigV4.parse_auth(a) do
          {:ok, %{service: "sns", region: r}} -> conn |> serve(opts, r) |> halt()
          _ -> conn
        end

      _ -> conn
    end
  end

  defp serve(conn, opts, region) do
    case Smalt.HTTP.CappedBody.read(conn, 1_000_000) do
      {:ok, body, conn} -> serve_body(conn, body, opts, region)
      {:too_large, conn} -> err(conn, 413, "RequestEntityTooLarge", "Request body exceeds the maximum allowed size.")
      {:error, _reason, conn} -> err(conn, 400, "InvalidParameterValue", "Request body could not be read.")
    end
  end

  defp serve_body(conn, body, opts, region) do
    verified =
      if Keyword.get(opts, :verify, true), do: SigV4.verify(conn, body, Keyword.fetch!(opts, :creds)), else: {:ok, nil}

    case verified do
      {:ok, _} -> action(conn, URI.decode_query(body), Keyword.fetch!(opts, :server), region)
      {:error, :mismatch} -> err(conn, 403, "SignatureDoesNotMatch", "The request signature we calculated does not match the signature you provided.")
      {:error, :unknown_key} -> err(conn, 403, "InvalidClientTokenId", "The security token included in the request is invalid.")
      {:error, _} -> err(conn, 403, "AccessDenied", "Access Denied")
    end
  end

  defp action(conn, p, s, region) do
    case p["Action"] do
      "CreateTopic" -> r(conn, SNS.create_topic(s, region, p["Name"]), fn arn -> "<CreateTopicResult><TopicArn>#{arn}</TopicArn></CreateTopicResult>" end)
      "DeleteTopic" -> SNS.delete_topic(s, p["TopicArn"]); ok(conn, "DeleteTopic", "")
      "ListTopics" ->
        m = SNS.list_topics(s) |> Enum.map_join(fn a -> "<member><TopicArn>#{a}</TopicArn></member>" end)
        ok(conn, "ListTopics", "<ListTopicsResult><Topics>#{m}</Topics></ListTopicsResult>")
      "Subscribe" ->
        attrs = SqsQuery.entries_all(p, "Attributes.entry") |> Map.new(&{&1["key"], &1["value"]})
        r(conn, SNS.subscribe(s, p["TopicArn"], p["Protocol"], p["Endpoint"], attrs), fn a -> "<SubscribeResult><SubscriptionArn>#{a}</SubscriptionArn></SubscribeResult>" end)
      "Unsubscribe" -> SNS.unsubscribe(s, p["SubscriptionArn"]); ok(conn, "Unsubscribe", "")
      "SetSubscriptionAttributes" ->
        r(conn, SNS.set_subscription_attribute(s, p["SubscriptionArn"], p["AttributeName"], p["AttributeValue"]), fn _ -> "" end, "SetSubscriptionAttributes")
      "GetSubscriptionAttributes" ->
        r(conn, SNS.get_subscription_attributes(s, p["SubscriptionArn"]), fn m ->
          e = Enum.map_join(m, fn {k, v} -> "<entry><key>#{esc(k)}</key><value>#{esc(v)}</value></entry>" end)
          "<GetSubscriptionAttributesResult><Attributes>#{e}</Attributes></GetSubscriptionAttributesResult>"
        end, "GetSubscriptionAttributes")
      a when a in ["ListSubscriptions", "ListSubscriptionsByTopic"] ->
        m = SNS.list_subscriptions(s, if(a == "ListSubscriptionsByTopic", do: p["TopicArn"]))
            |> Enum.map_join(fn v -> "<member><SubscriptionArn>#{v.arn}</SubscriptionArn><TopicArn>#{v.topic}</TopicArn><Protocol>#{v.protocol}</Protocol><Endpoint>#{v.endpoint}</Endpoint></member>" end)
        ok(conn, a, "<#{a}Result><Subscriptions>#{m}</Subscriptions></#{a}Result>")
      "Publish" ->
        attrs =
          for e <- SqsQuery.entries_all(p, "MessageAttributes.entry"), into: %{} do
            {e["Name"], %{type: e["Value.DataType"], value: e["Value.StringValue"]}}
          end
        topic = p["TopicArn"] || p["TargetArn"]
        r(conn, SNS.publish(s, region, topic, p["Message"], attrs, p["Subject"]), fn id -> "<PublishResult><MessageId>#{id}</MessageId></PublishResult>" end)
      other -> err(conn, 400, "InvalidAction", "Unknown action #{inspect(other)}")
    end
  end

  defp r(conn, res, f, name \\ nil)
  defp r(conn, {:ok, v}, f, name), do: ok(conn, name || action_name(f.(v)), f.(v))
  defp r(conn, :ok, f, name), do: ok(conn, name, f.(nil))
  defp r(conn, {:error, c, m}, _, _), do: err(conn, if(c == "NotFound", do: 404, else: 400), c, m)

  defp action_name(x), do: x |> String.slice(1..-1//1) |> String.split("Result") |> hd()

  defp ok(conn, name, inner) do
    inner = if String.starts_with?(inner, "<#{name}Result"), do: inner, else: inner
    sns_resp(conn, 200, "<#{name}Response xmlns=\"http://sns.amazonaws.com/doc/2010-03-31/\">#{inner}<ResponseMetadata><RequestId>#{rid()}</RequestId></ResponseMetadata></#{name}Response>")
  end

  defp err(conn, status, code, msg) do
    sns_resp(conn, status, "<ErrorResponse xmlns=\"http://sns.amazonaws.com/doc/2010-03-31/\"><Error><Type>Sender</Type><Code>#{code}</Code><Message>#{esc(msg)}</Message></Error><RequestId>#{rid()}</RequestId></ErrorResponse>")
  end

  defp sns_resp(conn, status, xml), do: conn |> put_resp_content_type("text/xml") |> send_resp(status, xml)
  defp rid, do: :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
  defp esc(s), do: s |> to_string() |> String.replace("&", "&amp;") |> String.replace("<", "&lt;") |> String.replace(">", "&gt;")
end
