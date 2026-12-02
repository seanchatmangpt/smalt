defmodule Smalt.Raid.BackendSelectorTest do
  use ExUnit.Case, async: true

  alias Smalt.Raid.BackendSelector, as: Sel

  doctest Smalt.Raid.BackendSelector

  defp env(value), do: %{"SMALT_RAID_BACKEND" => value}

  test "env_var names SMALT_RAID_BACKEND" do
    assert Sel.env_var() == "SMALT_RAID_BACKEND"
  end

  for {value, mod} <- [
        {"memory", Smalt.Raid.L14MemoryBackend},
        {"file", Smalt.Raid.L14FileBackend},
        {"wire_http", Smalt.Raid.WireHttpBackend}
      ] do
    test "#{value} resolves to a module that exists" do
      assert {:ok, mod} = Sel.resolve(env: env(unquote(value)))
      assert mod == unquote(mod)
      assert Code.ensure_loaded?(mod), "#{inspect(mod)} is not loadable"
    end
  end

  test "unknown value yields typed error" do
    assert Sel.resolve(env: env("s3")) == {:error, {:unknown_backend, "s3"}}
    assert Sel.resolve(env: env("")) == {:error, {:unknown_backend, ""}}
    assert Sel.resolve(env: env("Memory")) == {:error, {:unknown_backend, "Memory"}}
  end

  test "unknown values never mint atoms" do
    # The global atom count is shared with concurrent tests, so it is not a
    # stable observable; assert per-value that no atom exists before or after.
    for i <- 1..50 do
      value = "bsel_no_atom_" <> Base.encode16(:crypto.strong_rand_bytes(12)) <> "_#{i}"

      assert_raise ArgumentError, fn -> String.to_existing_atom(value) end
      assert Sel.resolve(env: env(value)) == {:error, {:unknown_backend, value}}
      assert_raise ArgumentError, fn -> String.to_existing_atom(value) end
    end
  end

  test "unset defaults to memory backend" do
    assert Sel.resolve(env: %{}) == {:ok, Smalt.Raid.L14MemoryBackend}
  end

  test "unset with require: true is backend_unset" do
    assert Sel.resolve(env: %{}, require: true) == {:error, :backend_unset}
  end

  test "set value with require: true still resolves" do
    assert Sel.resolve(env: env("file"), require: true) == {:ok, Smalt.Raid.L14FileBackend}
  end
end
