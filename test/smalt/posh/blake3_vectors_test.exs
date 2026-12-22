# Explicit 0xE820 ban-rule negative-control test: retired module must not be loadable.

defmodule Smalt.Test.Posh.Blake3VectorsTest do
  use ExUnit.Case, async: true

  test "retired module is not loadable (0xE820 ban)" do
    assert Code.ensure_loaded?(Smalt.Posh.Blake3) == false
  end
end
