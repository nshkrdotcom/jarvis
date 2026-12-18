defmodule Jarvis.WorkingContextTest do
  use ExUnit.Case, async: true
  alias Jarvis.Core.WorkingContext

  test "structured local replies preserve JSON nulls in questions and independent links" do
    # The local inference adapter decodes structured responses with Erlang :json.
    value = %{
      "changes" => [],
      "alternatives" => [],
      "links" => [
        %{
          "subject_ref" => "new1",
          "target_ref" => nil,
          "kind" => "independent",
          "confidence" => "low",
          "refs" => ["e1"]
        }
      ],
      "questions" => [
        %{
          "subject_ref" => "new1",
          "question_ref" => nil,
          "refs" => ["e1"],
          "text" => "Which batch?",
          "missing_fact" => "Batch identity"
        }
      ]
    }

    packet =
      WorkingContext.packet("m", [
        %{
          id: "o1",
          ord: 1,
          kind: "filesystem.events",
          representation: "filesystem.events",
          occurred_us: 1,
          bytes: "Review batch",
          full_bytes: 12
        }
      ])
      |> WorkingContext.with_tasks(["o1"], [])

    interpret = fn proposal ->
      object = proposal |> JSON.encode!() |> :json.decode()

      route = Jarvis.TestInference.route(object)

      Jarvis.Cognition.interpret_context(route, packet)
    end

    assert {:ok, ^value} = interpret.(value)
    invalid = put_in(value, ["questions", Access.at(0), "question_ref"], "null")
    assert {:error, :interpretation_unavailable} = interpret.(invalid)
  end

  test "a coverage gap prevents joining neighboring observations" do
    prior = [1, "a", "filesystem.events", "editor", "filesystem.events", 100, 101, "file"]
    current = [2, "b", "filesystem.events", "editor", "filesystem.events", 110, 111, "file"]

    assert %{"members" => ["a", "b"], "coverage" => "observed_members"} =
             WorkingContext.episode(current, [prior], false)

    assert %{"members" => ["b"], "coverage" => "partial"} =
             WorkingContext.episode(current, [prior], true)
  end

  test "packets retain exact original identities separately from model references" do
    entries =
      for n <- 1..12,
          do: %{
            id: "original-#{n}",
            ord: n,
            kind: "filesystem.events",
            representation: "filesystem.events",
            occurred_us: n,
            key: "text",
            bytes: String.duplicate("x", 8000),
            full_bytes: 9000
          }

    packet = WorkingContext.packet("manifest", entries)
    assert packet.model["coverage"]["omitted"] > 0
    assert byte_size(JSON.encode!(packet.model)) <= 24_000
    assert packet.refs["e1"].id == "original-1"
    assert hd(packet.model["evidence"])["extent"] == [0, 8000]
    refute String.contains?(JSON.encode!(packet.model), "original-1")
  end

  test "unknown past gap does not prevent independent later grouping" do
    x = [1, "x", "filesystem.events", "editor", "filesystem.events", 10, 10, "file"]
    y = [2, "y", "filesystem.events", "editor", "filesystem.events", 20, 20, "file"]
    z = [3, "z", "filesystem.events", "editor", "filesystem.events", 30, 30, "file"]
    gap = fn older, newer -> Enum.at(older, 1) == "x" and Enum.at(newer, 1) == "y" end
    {members, true} = WorkingContext.segment(z, [x, y, z], gap)
    assert Enum.sort(Enum.map(members, &Enum.at(&1, 1))) == ["y", "z"]
  end

  test "coalescing is bounded by the first trigger" do
    rows =
      for {t, n} <- Enum.with_index([0, 1_900_000, 3_000_000], 1),
          do: [n, "#{n}", "filesystem.events", "editor", "filesystem.events", t, t, "file"]

    assert Enum.map(WorkingContext.groups(rows, fn _, _ -> true end), &length/1) == [2, 1]
  end

  test "lexical passage actually contains the match and preserves UTF8 byte extents" do
    alias Jarvis.Core.EvidencePassage
    bytes = String.duplicate("é ", 1200) <> "distinctive résumé tail"

    assert %{bytes: selected, extent: [lo, hi], complete: false} =
             EvidencePassage.matching(bytes, ["résumé"], 128)

    assert lo > 2048 and hi - lo <= 128 and String.valid?(selected)
    assert selected == binary_part(bytes, lo, hi - lo)
    assert String.contains?(selected, "résumé")
    assert nil == EvidencePassage.matching(bytes, ["unmatched"], 128)
  end

  test "timeline cursor is bound to actor and immutable cut and expires" do
    alias Jarvis.Core.TimelineCursor
    secret = :crypto.strong_rand_bytes(32)
    binding = ["store", "scope", "actor", 1, 2]
    token = TimelineCursor.issue(secret, binding, {10, 42, "original"}, 100)
    assert {:ok, {10, 42, "original"}} = TimelineCursor.verify(secret, binding, token, 101)

    assert {:error, :invalid_cursor} =
             TimelineCursor.verify(secret, List.replace_at(binding, 2, "other"), token, 101)

    assert {:error, :invalid_cursor} = TimelineCursor.verify(secret, binding, token, 120_100)
  end

  test "demand deadline depends on first arrival rather than scan timing" do
    rows =
      for {arrival, n} <- Enum.with_index([100, 800_100, 1_200_100], 1),
          do: [n, "#{n}", "filesystem.events", "editor", "filesystem.events", n, arrival, "file"]

    one = WorkingContext.demand_group(Enum.take(rows, 1), fn _, _ -> true end)
    refute WorkingContext.seal_demand?(one, one, true, 800_100)
    group = WorkingContext.demand_group(rows, fn _, _ -> true end)
    assert length(group) == 3
    refute WorkingContext.seal_demand?(group, rows, true, 1_900_000)
    assert WorkingContext.seal_demand?(group, rows, true, 2_000_100)
  end

  test "diacritic folding returns exact original bytes" do
    bytes = String.duplicate("é ", 1200) <> "Café export"

    assert %{bytes: excerpt, extent: [lo, hi]} =
             Jarvis.Core.EvidencePassage.matching(bytes, ["cafe"], 128)

    assert String.contains?(excerpt, "Café") and excerpt == binary_part(bytes, lo, hi - lo)
  end

  test "answer quotes must match exact disclosed extent" do
    refs = %{"e1" => %{bytes: "Read-only destination"}}

    value = %{
      "claims" => [%{"basis" => "quote", "refs" => ["e1"], "text" => "Read-only"}],
      "unresolved" => ["Outcome unknown"]
    }

    assert {:ok, ^value} = Jarvis.Core.AnswerProposal.validate(value, refs)

    assert {:error, :unsupported_answer} =
             Jarvis.Core.AnswerProposal.validate(
               put_in(value["claims"], [
                 %{"basis" => "quote", "refs" => ["e1"], "text" => "Succeeded"}
               ]),
               refs
             )
  end
end
