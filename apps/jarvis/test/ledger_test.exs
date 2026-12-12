defmodule Jarvis.LedgerTest do
  use ExUnit.Case, async: true
  alias Jarvis.Core.Ledger

  test "the persisted ledger requires every current field, even if empty" do
    data = Ledger.new()
    assert Ledger.valid?(data)

    for key <- Map.keys(data) do
      refute Ledger.valid?(Map.delete(data, key)), "accepted missing #{key}"
    end

    refute Ledger.valid?(Map.put(data, "unknown", nil))
  end
end
