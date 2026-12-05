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
