# SBKEY (J08 fail-closed contract): `SasVerifier.shared_key/0` refuses unset
# or sub-32B `:sb_shared_key` values with `{:error, :missing_sb_shared_key}`
# instead of falling back to a predictable dev key. A 12-byte configured key
# is also refused at boot with a typed error (SasVerifier.validate_boot_key!/0)
# — never silently accepted. Chicago: real SasVerifier, no mocks.
defmodule Smalt.Integration.SbkeyBootConfigTest do
  use ExUnit.Case, async: false

  alias Smalt.Amqp.SasVerifier

  setup do
    prev_key = Application.get_env(:smalt, :sb_shared_key)
    prev_probe = Application.get_env(:smalt, :sb_dev_probe)

    on_exit(fn ->
      if prev_key == nil do
        Application.delete_env(:smalt, :sb_shared_key)
      else
        Application.put_env(:smalt, :sb_shared_key, prev_key)
      end

      if prev_probe == nil do
        Application.delete_env(:smalt, :sb_dev_probe)
      else
        Application.put_env(:smalt, :sb_dev_probe, prev_probe)
      end
    end)

    :ok
  end

  test "nil config -> fails closed with {:error, :missing_sb_shared_key}" do
    with_nil_key(fn ->
      :persistent_term.erase({SasVerifier, :dev_key})

      assert SasVerifier.shared_key() == {:error, :missing_sb_shared_key}
    end)
  end

  test "12-byte configured key is refused at boot with a typed error" do
    Application.put_env(:smalt, :sb_shared_key, "ws8sharedkey")

    try do
      assert_raise ArgumentError, ~r/:sb_shared_key/, fn ->
        SasVerifier.validate_boot_key!()
      end
    after
      Application.delete_env(:smalt, :sb_shared_key)
    end
  end

  # J08 fail-closed: a sub-floor key never reaches the HMAC and no longer
  # falls back to a predictable dev key — shared_key/0 returns a typed error.
  test "12-byte configured key never reaches the HMAC; fails closed" do
    Application.put_env(:smalt, :sb_dev_probe, nil)
    Application.put_env(:smalt, :sb_shared_key, "ws8sharedkey")

    try do
      :persistent_term.erase({SasVerifier, :dev_key})
      assert SasVerifier.shared_key() == {:error, :missing_sb_shared_key}
    after
      Application.delete_env(:smalt, :sb_shared_key)
      Application.delete_env(:smalt, :sb_dev_probe)
      :persistent_term.erase({SasVerifier, :dev_key})
    end
  end

  defp with_nil_key(fun) do
    previous = Application.get_env(:smalt, :sb_shared_key)
    Application.delete_env(:smalt, :sb_shared_key)

    try do
      fun.()
    after
      if previous, do: Application.put_env(:smalt, :sb_shared_key, previous)
      :persistent_term.erase({SasVerifier, :dev_key})
    end
  end
end
