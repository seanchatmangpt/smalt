defmodule Smalt.SafeTermTest do
  use ExUnit.Case, async: false

  setup do
    prev = Application.get_env(:smalt, :safe_binary_to_term)

    on_exit(fn ->
      if prev == nil do
        Application.delete_env(:smalt, :safe_binary_to_term)
      else
        Application.put_env(:smalt, :safe_binary_to_term, prev)
      end
    end)

    :ok
  end

  # External term format: ATOM_UTF8_EXT (118) for a never-before-seen atom name.
  defp fresh_atom_payload do
    name = "smalt_safe_term_hostile_#{System.unique_integer([:positive])}"
    <<131, 119, byte_size(name)::8, name::binary>>
  end

  test "roundtrip works with flag on and off" do
    term = {:ok, %{"a" => [1, 2, 3]}, "bin"}
    bin = :erlang.term_to_binary(term)

    Application.put_env(:smalt, :safe_binary_to_term, false)
    assert Smalt.SafeTerm.decode(bin) == term

    Application.put_env(:smalt, :safe_binary_to_term, true)
    assert Smalt.SafeTerm.decode(bin) == term
  end

  test "default (flag unset) is safe and rejects fresh atoms" do
    Application.delete_env(:smalt, :safe_binary_to_term)
    assert_raise ArgumentError, fn -> Smalt.SafeTerm.decode(fresh_atom_payload()) end
  end

  test "hostile fresh-atom payload is rejected only with flag on" do
    Application.put_env(:smalt, :safe_binary_to_term, true)
    assert_raise ArgumentError, fn -> Smalt.SafeTerm.decode(fresh_atom_payload()) end

    Application.put_env(:smalt, :safe_binary_to_term, false)
    assert is_atom(Smalt.SafeTerm.decode(fresh_atom_payload()))
  end
end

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
