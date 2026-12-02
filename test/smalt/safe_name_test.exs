defmodule Smalt.SafeNameTest do
  use ExUnit.Case, async: false

  setup do
    prev = Application.get_env(:smalt, :strict_names)

    on_exit(fn ->
      if is_nil(prev),
        do: Application.delete_env(:smalt, :strict_names),
        else: Application.put_env(:smalt, :strict_names, prev)
    end)

    :ok
  end

  test "passthrough when strict_names is off" do
    Application.put_env(:smalt, :strict_names, false)
    assert Smalt.SafeName.segment!("../etc/passwd") == "../etc/passwd"
  end

  test "strict mode accepts safe names and rejects unsafe ones" do
    Application.put_env(:smalt, :strict_names, true)
    assert Smalt.SafeName.segment!("sub-1.a_b") == "sub-1.a_b"
    assert Smalt.SafeName.segment!(String.duplicate("a", 255)) |> byte_size() == 255

    for bad <- ["../x", "a..b", "a/b", "", ".hidden", "a b", String.duplicate("a", 256)] do
      assert_raise ArgumentError, fn -> Smalt.SafeName.segment!(bad) end
    end
  end
end
