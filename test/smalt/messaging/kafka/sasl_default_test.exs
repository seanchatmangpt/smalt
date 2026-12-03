defmodule Smalt.Messaging.Kafka.SaslDefaultTest do
  # Mutates global :smalt, :kafka app env — must not run async.
  use ExUnit.Case, async: false

  alias Smalt.Messaging.Kafka.Sasl

  setup do
    prior = Application.fetch_env(:smalt, :kafka)

    on_exit(fn ->
      case prior do
        {:ok, v} -> Application.put_env(:smalt, :kafka, v)
        :error -> Application.delete_env(:smalt, :kafka)
      end
    end)

    :ok
  end

  defp plain(user, pass), do: {:ok, "", user, pass}

  describe "default (sasl_required unset) is fail-closed" do
    setup do
      Application.delete_env(:smalt, :kafka)
      :ok
    end

    test "required?/0 is true" do
      assert Sasl.required?()
    end

    test "blank credentials are refused" do
      assert {:refused, :invalid_client} = Sasl.authenticate(:plain, plain("", ""))
      assert {:refused, :invalid_client} = Sasl.authenticate(:plain, plain("alice", ""))
      assert {:refused, :invalid_client} = Sasl.authenticate(:plain, plain("", "pw"))
    end

    test "non-blank pair with no credential store is refused" do
      assert {:refused, :invalid_client} = Sasl.authenticate(:plain, plain("alice", "pw"))
    end

    test "wrong password is refused, correct pair is admitted" do
      Application.put_env(:smalt, :kafka, sasl_credentials: %{"alice" => "secret"})
      assert Sasl.required?()
      assert {:refused, :invalid_client} = Sasl.authenticate(:plain, plain("alice", "wrong"))
      assert {:refused, :invalid_client} = Sasl.authenticate(:plain, plain("bob", "secret"))
      assert {:ok, "alice"} = Sasl.authenticate(:plain, plain("alice", "secret"))
    end
  end

  describe "explicit sasl_required: false (documented dev mode)" do
    setup do
      Application.put_env(:smalt, :kafka, sasl_required: false)
      :ok
    end

    test "required?/0 is false" do
      refute Sasl.required?()
    end

    test "any non-blank pair is admitted, blank still refused" do
      assert {:ok, "anyone"} = Sasl.authenticate(:plain, plain("anyone", "anything"))
      assert {:refused, :invalid_client} = Sasl.authenticate(:plain, plain("anyone", ""))
    end
  end
end
