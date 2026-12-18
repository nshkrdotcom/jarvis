defmodule Jarvis.PairedIdentityTest do
  use ExUnit.Case, async: true
  alias Jarvis.Contracts.Canonical

  defp hex(s), do: Base.decode16!(s, case: :lower)

  test "canonical bytes preserve type, signed integers and field bounds" do
    assert {:ok, encoded} = Canonical.encode(["x", 1, nil])
    assert encoded == hex("060000000305000000017803000000000000000100")
    assert {:ok, <<3, -1::signed-64>>} = Canonical.encode(-1)
    refute Canonical.encode("a") == Canonical.encode({:bytes, "a"})
    assert {:error, :invalid_encoding} = Canonical.encode(1.0)
    assert {:error, :invalid_encoding} = Canonical.encode(<<255>>)
    assert {:error, :invalid_encoding} = Canonical.encode(9_223_372_036_854_775_808)

    assert {:error, :invalid_encoding} =
             Canonical.encode(Enum.reduce(1..13, nil, fn _, x -> [x] end))

    assert {:error, :too_large} =
             Canonical.encode(List.duplicate(String.duplicate("x", 2048), 130))
  end
end
