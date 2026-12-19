defmodule Smalt.AmqpSbAuthRulesTest do
  use ExUnit.Case, async: false

  alias Smalt.Amqp.{SasVerifier, SbAuthRules}

  @endpoint "sb://127.0.0.1:5672"
  @root_skn "RootManageSharedAccessKey"
  @configured_key Base.encode64(:crypto.strong_rand_bytes(32))

  setup do
    prev_key = Application.get_env(:smalt, :sb_shared_key)
    Application.put_env(:smalt, :sb_shared_key, @configured_key)

    on_exit(fn ->
      case prev_key do
        nil -> Application.delete_env(:smalt, :sb_shared_key)
        val -> Application.put_env(:smalt, :sb_shared_key, val)
      end
    end)

    uniq = System.unique_integer([:positive])
    now = 1_800_000_000
    {:ok, uniq: uniq, now: now, se: now + 300}
  end

  defp sign_sas_token(sr, skn, key, se) do
    encoded_sr = URI.encode_www_form(sr)

    sig =
      :crypto.mac(:hmac, :sha256, key, "#{encoded_sr}\n#{se}")
      |> Base.encode64()
      |> URI.encode_www_form()

    "SharedAccessSignature sr=#{encoded_sr}&sig=#{sig}&se=#{se}&skn=#{skn}"
  end

  describe "SasVerifier missing :sb_shared_key negative control" do
    test "fails closed when :sb_shared_key is unset", %{now: now, se: se} do
      Application.delete_env(:smalt, :sb_shared_key)
      token = sign_sas_token(@endpoint, @root_skn, SasVerifier.dev_shared_key(), se)

      assert {:error, {status, _desc}} = SasVerifier.verify(token, @endpoint, now)
      assert status in [401, 500]
    end
  end

  describe "SbAuthRules.right_authorizes?/2" do
    test "fails closed on nil rights" do
      for action <- [:send, :listen, :manage] do
        refute SbAuthRules.right_authorizes?(nil, action)
      end
    end

    test "enforces explicit rights hierarchy" do
      assert SbAuthRules.right_authorizes?([:send], :send)
      refute SbAuthRules.right_authorizes?([:send], :listen)
      refute SbAuthRules.right_authorizes?([:send], :manage)

      assert SbAuthRules.right_authorizes?([:listen], :listen)
      refute SbAuthRules.right_authorizes?([:listen], :send)

      for action <- [:send, :listen, :manage] do
        assert SbAuthRules.right_authorizes?([:manage], action)
      end
    end
  end

  describe "cross-queue sr audience isolation" do
    test "rejects rule token presented for a different queue sr", %{uniq: uniq, now: now, se: se} do
      queue_a = "queue-a-#{uniq}"
      queue_b = "queue-b-#{uniq}"
      rule_name = "rule-#{uniq}"

      assert {:ok, rule} = SbAuthRules.put_rule(queue_a, rule_name, [:send])

      matching_sr = "#{@endpoint}/#{queue_a}"
      matching_token = sign_sas_token(matching_sr, rule_name, rule.primary_key, se)
      assert {:ok, claims} = SasVerifier.verify(matching_token, @endpoint, now)
      assert claims.rights == [:send]

      wrong_sr = "#{@endpoint}/#{queue_b}"
      wrong_token = sign_sas_token(wrong_sr, rule_name, rule.primary_key, se)

      assert {:error, {401, "INVALID_LOCAL_SAS"}} =
               SasVerifier.verify(wrong_token, @endpoint, now)
    end
  end

  describe "SbAuthRules CRUD & key rotation" do
    test "put/get/list/regenerate_keys and :last_rule delete guard", %{uniq: uniq} do
      queue = "crud-q-#{uniq}"
      r1 = "r1-#{uniq}"
      r2 = "r2-#{uniq}"

      assert {:ok, rule1} = SbAuthRules.put_rule(queue, r1, [:send])
      assert {:ok, ^rule1} = SbAuthRules.get_rule(queue, r1)
      assert {:error, :last_rule} = SbAuthRules.delete_rule(queue, r1)

      assert {:ok, rotated} = SbAuthRules.regenerate_keys(queue, r1, "primaryKey")
      refute rotated.primary_key == rule1.primary_key
      assert rotated.secondary_key == rule1.secondary_key

      assert {:ok, _rule2} = SbAuthRules.put_rule(queue, r2, [:listen])
      assert [^r1, ^r2] = SbAuthRules.list_rules(queue) |> Enum.map(& &1.name)
      assert :ok = SbAuthRules.delete_rule(queue, r2)
      assert {:error, :not_found} = SbAuthRules.get_rule(queue, r2)
    end
  end
end
