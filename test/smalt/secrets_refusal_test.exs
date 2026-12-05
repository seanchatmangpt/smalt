defmodule Smalt.SecretsRefusalTest do
  use ExUnit.Case, async: false

  alias Smalt.Secrets

  @env "SMALT_SECRETS_REFUSAL_TEST_VAR"
  @key :secrets_refusal_test_key

  setup do
    prev = Application.get_env(:smalt, :secrets_refusal_test_key)
    System.delete_env(@env)
    Application.delete_env(:smalt, :secrets_refusal_test_key)

    on_exit(fn ->
      System.delete_env(@env)

      if prev == nil do
        Application.delete_env(:smalt, :secrets_refusal_test_key)
      else
        Application.put_env(:smalt, :secrets_refusal_test_key, prev)
      end
    end)
  end

  test "unset yields typed refusal naming sources only" do
    assert {:error, {:secret_unset, @env, @key}} = Secrets.fetch(@env, @key)
  end

  test "empty values are refused" do
    System.put_env(@env, "")
    Application.put_env(:smalt, :secrets_refusal_test_key, "")
    assert {:error, {:secret_unset, _, _}} = Secrets.fetch(@env, @key)
  end

  test "fetch! still raises ArgumentError without leaking a value" do
    e = assert_raise ArgumentError, fn -> Secrets.fetch!(@env, @key) end
    assert e.message =~ @env
  end

  test "env wins over config; config is the fallback" do
    Application.put_env(:smalt, :secrets_refusal_test_key, "from-config")
    assert {:ok, "from-config"} = Secrets.fetch(@env, @key)
    System.put_env(@env, "from-env")
    assert "from-env" == Secrets.fetch!(@env, @key)
  end
end
