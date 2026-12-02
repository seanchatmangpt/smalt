defmodule Smalt.Surety.VoterTest do
  use ExUnit.Case, async: true
  doctest Smalt.Surety.Voter

  alias Smalt.Surety.{SeuInjector, Voter}

  test "all replicas agree" do
    assert Voter.vote("abc", "abc", "abc") == {:ok, "abc"}
  end

  test "one faulty replica in any position is masked" do
    assert Voter.vote("bad", "abc", "abc") == {:ok, "abc"}
    assert Voter.vote("abc", "bad", "abc") == {:ok, "abc"}
    assert Voter.vote("abc", "abc", "bad") == {:ok, "abc"}
  end

  test "all differ is refused with typed error" do
    assert Voter.vote("a", "b", "c") == {:error, :no_majority}
  end

  test "non-binary input is typed error, not a raise" do
    assert Voter.vote("a", nil, "a") == {:error, :invalid_input}
  end

  test "voter masks a real injected SEU on one replica" do
    golden = <<1, 2, 3, 4>>
    {:ok, upset, _idx, _s} = SeuInjector.inject(golden, SeuInjector.new(7))
    assert Voter.vote(golden, upset, golden) == {:ok, golden}
  end

  test "identical wrong pair outvotes the correct replica (TMR limit)" do
    assert Voter.vote("bad", "bad", "abc") == {:ok, "bad"}
    assert Voter.vote("abc", "bad", "bad") == {:ok, "bad"}
  end

  test "unequal-length replicas compare byte-for-byte" do
    assert Voter.vote("abc", "abcd", "abc") == {:ok, "abc"}
    assert Voter.vote("a", "ab", "abc") == {:error, :no_majority}
  end

  test "non-binary in position a and c is typed error" do
    assert Voter.vote(nil, "a", "a") == {:error, :invalid_input}
    assert Voter.vote("a", "a", :x) == {:error, :invalid_input}
  end

  test "empty binaries all agree" do
    assert Voter.vote(<<>>, <<>>, <<>>) == {:ok, <<>>}
  end
end
