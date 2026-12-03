defmodule Smalt.Hw.SignerSeedTest do
  use ExUnit.Case, async: false

  alias Smalt.Hw.Signer

  setup do
    env = System.get_env("SMALT_HW_SEED")
    cfg = Application.fetch_env(:smalt, :hw_seed)

    on_exit(fn ->
      if env, do: System.put_env("SMALT_HW_SEED", env), else: System.delete_env("SMALT_HW_SEED")

      case cfg do
        {:ok, v} -> Application.put_env(:smalt, :hw_seed, v)
        :error -> Application.delete_env(:smalt, :hw_seed)
      end
    end)

    System.delete_env("SMALT_HW_SEED")
    Application.delete_env(:smalt, :hw_seed)
    :ok
  end

  test "unconfigured seed is refused, no literal fallback" do
    assert_raise ArgumentError, ~r/credential unset/, fn -> Signer.seed() end
  end

  test "empty env seed is refused" do
    System.put_env("SMALT_HW_SEED", "")
    assert_raise ArgumentError, fn -> Signer.seed() end
  end

  test "config seed yields a deterministic 32-byte seed and 64-byte signature" do
    Application.put_env(:smalt, :hw_seed, "explicit-test-seed")
    assert byte_size(Signer.seed()) == 32
    assert Signer.seed() == Signer.seed()
    assert byte_size(Signer.sign("digest")) == 64
  end

  test "env seed takes precedence over config" do
    Application.put_env(:smalt, :hw_seed, "config-seed")
    System.put_env("SMALT_HW_SEED", "env-seed")
    env_pub = Signer.public_key()
    System.delete_env("SMALT_HW_SEED")
    refute env_pub == Signer.public_key()
  end
end
