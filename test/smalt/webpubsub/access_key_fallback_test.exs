defmodule Smalt.WebPubSub.AccessKeyFallbackTest do
  use ExUnit.Case, async: false

  # The router's access_key/0 is a thin call to Smalt.Secrets.fetch!/2 with
  # these exact arguments; this pins the refusal/success contract for them.
  @env "SMALT_WPS_ACCESS_KEY"
  @cfg :web_pubsub_access_key

  setup do
    env = System.get_env(@env)
    cfg = Application.fetch_env(:smalt, @cfg)

    on_exit(fn ->
      if env, do: System.put_env(@env, env), else: System.delete_env(@env)

      case cfg do
        {:ok, v} -> Application.put_env(:smalt, @cfg, v)
        :error -> Application.delete_env(:smalt, @cfg)
      end
    end)

    System.delete_env(@env)
    Application.delete_env(:smalt, @cfg)
    :ok
  end

  test "unconfigured access key is refused" do
    assert_raise ArgumentError, ~r/credential unset/, fn ->
      Smalt.Secrets.fetch!(@env, @cfg)
    end
  end

  test "configured access key is returned" do
    Application.put_env(:smalt, @cfg, "explicit-test-key")
    assert Smalt.Secrets.fetch!(@env, @cfg) == "explicit-test-key"
  end

  test "env access key overrides config" do
    Application.put_env(:smalt, @cfg, "config-key")
    System.put_env(@env, "env-key")
    assert Smalt.Secrets.fetch!(@env, @cfg) == "env-key"
  end
end
