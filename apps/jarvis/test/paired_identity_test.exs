defmodule Jarvis.PairedIdentityTest do
  use ExUnit.Case, async: true
  alias Jarvis.Contracts.{Canonical, EvidenceIdentity}

  @secret :binary.list_to_bin(Enum.to_list(0..31))

  defp edit do
    %EvidenceIdentity{
      kind: "editor.change",
      schema: 1,
      upstream_key: "buf-4",
      upstream_rev: "session-3/rev-1",
      representation: "editor.text",
      origins: [["d4", 41, 41, nil, 1_000_000, 1_000_001]],
      resource: "L/file-7",
      occurred_us: 1_000_000,
      time_basis: "source_utc",
      uncertainty_us: nil,
      fields: %{},
      parts: [
        %{
          key: "text",
          media: "text/plain",
          fidelity: "source_text",
          bytes: "timeout=3",
          extent: nil
        }
      ]
    }
  end

  defp identity(item), do: EvidenceIdentity.item(@secret, "A", "S", item)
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

  test "the journal and host share literal 0690 item and checkpoint-bound batch bytes" do
    assert {:ok, id} = identity(edit())
    assert id.digest == hex("9c89b5acb15505b324eb89b84f740431799943bec8ced01df724d1f55408e51c")
    assert {:ok, cp} = Canonical.encode(%{"v" => 1, "buffer" => "buf-4", "version" => 1})
    assert {:ok, batch} = EvidenceIdentity.batch("A", "S", "X", 1, [id.digest], nil, cp)
    assert batch == hex("bf32ef21b04474fa676cd5c46250944b4368d8db6545d93e547a66520b2e3a62")

    assert {:ok, changed} =
             identity(%{edit() | origins: [["d4", 41, 42, nil, 1_000_000, 1_000_001]]})

    refute changed.digest == id.digest

    assert {:ok, changed_batch} =
             EvidenceIdentity.batch("A", "S", "X", 1, [changed.digest], nil, cp)

    refute changed_batch == batch
  end

  test "0710 representation siblings share occurrence and retain distinct revisions" do
    item = %{edit() | upstream_key: "save-41", upstream_rev: "v1"}
    assert {:ok, text} = identity(item)
    assert {:ok, measured} = identity(%{item | representation: "editor.measured", parts: []})
    assert measured.native_key == text.native_key

    assert text.native_key ==
             hex("cdd0a5189f104beb1191ce33656ff9b5d757962b4f4e6978bf676de54f487e7b")

    assert text.native_rev ==
             hex("8d79481ba693fb4f67d6eb71a5f68b66117b682c93f6b065dc2e61d7bce6cfe4")

    assert measured.native_rev ==
             hex("13f7c621a4d7855fdfa67768cce145c33beefd2f025fb68713fbe94d54cbf7a9")
  end

  test "disjoint origin order normalizes while ambiguous origins and duplicate parts fail" do
    other = ["d4", 43, 43, nil, nil, nil]
    rows = [other | edit().origins]

    assert identity(%{edit() | origins: rows}) ==
             identity(%{edit() | origins: Enum.reverse(rows)})

    assert {:error, :invalid_origin} = identity(%{edit() | origins: [other, other]})

    assert {:error, :invalid_origin} =
             identity(%{edit() | origins: [["d4", 1, 0, nil, nil, nil]]})

    assert {:error, :invalid_part} = identity(%{edit() | parts: edit().parts ++ edit().parts})
  end
end
