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
          kind: "editor.change",
          representation: "editor.text",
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

  test "one desktop locator does not merge windows or accept conflicting window evidence" do
    alias Jarvis.Core.SourceItem
    alias Jarvis.Contracts.EvidenceIdentity
    descriptor = %{adapter: "desktop", locator: "desktop", representation: "desktop.measured"}
    a = String.duplicate("a", 32)
    b = String.duplicate("b", 32)

    item = %EvidenceIdentity{
      kind: "desktop.accessibility",
      schema: 1,
      upstream_key: "event",
      upstream_rev: "observed",
      representation: descriptor.representation,
      origins: [["boot", 1, 1, nil, 10, 11]],
      resource: "desktop:" <> a,
      occurred_us: 10,
      time_basis: "observed_by_host",
      uncertainty_us: 100,
      fields: %{"window" => a, "role" => "invoke", "control" => "button", "protected" => false},
      parts: []
    }

    assert SourceItem.valid?(item, descriptor)
    refute SourceItem.valid?(%{item | resource: "desktop"}, descriptor)
    refute SourceItem.valid?(%{item | resource: "desktop:" <> b}, descriptor)
    refute SourceItem.valid?(%{item | resource: "other:" <> a}, descriptor)

    row = fn id, window, n ->
      [n, id, item.kind, "native", item.representation, n, n, "desktop:" <> window]
    end

    assert %{"members" => ["first", "return"]} =
             WorkingContext.episode(
               row.("return", a, 3),
               [row.("first", a, 1), row.("other", b, 2)],
               false
             )
  end

  test "a coverage gap prevents joining neighboring observations" do
    prior = [1, "a", "editor.change", "editor", "editor.text", 100, 101, "file"]
    current = [2, "b", "editor.change", "editor", "editor.text", 110, 111, "file"]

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
            kind: "editor.change",
            representation: "editor.text",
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
    x = [1, "x", "editor.change", "editor", "editor.text", 10, 10, "file"]
    y = [2, "y", "editor.change", "editor", "editor.text", 20, 20, "file"]
    z = [3, "z", "editor.change", "editor", "editor.text", 30, 30, "file"]
    gap = fn older, newer -> Enum.at(older, 1) == "x" and Enum.at(newer, 1) == "y" end
    {members, true} = WorkingContext.segment(z, [x, y, z], gap)
    assert Enum.sort(Enum.map(members, &Enum.at(&1, 1))) == ["y", "z"]
  end

  test "coalescing is bounded by the first trigger" do
    rows =
      for {t, n} <- Enum.with_index([0, 1_900_000, 3_000_000], 1),
          do: [n, "#{n}", "editor.change", "editor", "editor.text", t, t, "file"]

    assert Enum.map(WorkingContext.groups(rows, fn _, _ -> true end), &length/1) == [2, 1]

    assert %{
             "transitions" => [
               %{"kind" => "observed_editor_revisions", "elapsed_us" => 1_900_000} | _
             ]
           } = WorkingContext.features(rows)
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
          do: [n, "#{n}", "editor.change", "editor", "editor.text", n, arrival, "file"]

    one = WorkingContext.demand_group(Enum.take(rows, 1), fn _, _ -> true end)
    refute WorkingContext.seal_demand?(one, one, true, 800_100)
    group = WorkingContext.demand_group(rows, fn _, _ -> true end)
    assert length(group) == 3
    refute WorkingContext.seal_demand?(group, rows, true, 1_900_000)
    assert WorkingContext.seal_demand?(group, rows, true, 2_000_100)
  end

  test "measured exact operation support admits retry but not unidentified repetition" do
    rows =
      for {_role, n} <- Enum.with_index(~w(invoke blocker invoke), 1),
          do: [n, "o#{n}", "desktop.accessibility", "native", "desktop.measured", n, n, "window"]

    entries =
      for {role, n} <- Enum.with_index(~w(invoke blocker invoke), 1),
          do: %{
            id: "o#{n}",
            ord: n,
            kind: "desktop.accessibility",
            representation: "desktop.measured",
            occurred_us: n,
            key: "fields",
            bytes: role,
            full_bytes: byte_size(role),
            fields: %{
              "window" => "window",
              "role" => role,
              "target" => "export",
              "protected" => false
            }
          }

    measured = %{"coverage" => "observed_members", "features" => WorkingContext.features(rows)}

    packet =
      WorkingContext.packet("manifest", entries)
      |> WorkingContext.with_tasks(~w(o1 o2 o3), [])
      |> WorkingContext.with_measurements(measured)

    assert [%{"kind" => "retry", "refs" => ~w(e1 e2 e3)}] = packet.relations

    proposal = %{
      "changes" => [
        %{
          "operation" => "assert",
          "subject_ref" => "new1",
          "field" => "stage",
          "value" => "retry",
          "confidence" => "medium",
          "refs" => ~w(e1 e2 e3)
        }
      ],
      "links" => [],
      "alternatives" => [],
      "questions" => []
    }

    assert {:ok, _} = Jarvis.Core.CognitiveProposal.validate(proposal, packet)

    assert {:error, :unsupported_proposal} =
             Jarvis.Core.CognitiveProposal.validate(proposal, %{packet | relations: []})

    partial = WorkingContext.with_measurements(packet, Map.put(measured, "coverage", "partial"))
    assert partial.relations == []
    manifest = WorkingContext.input_manifest(packet, "route", 3)

    refute manifest ==
             WorkingContext.input_manifest(
               put_in(packet.model["purpose"], "different"),
               "route",
               3
             )
  end

  test "opaque button interpretation accepts only independently supported current citations" do
    alias Jarvis.Core.CognitiveProposal

    entries =
      for {role, n} <- Enum.with_index(~w(invoke blocker invoke queue_ack), 1) do
        fields = %{
          "window" => "private-window",
          "role" => role,
          "control" => "private-control",
          "target" => "private-control",
          "protected" => false
        }

        text = JSON.encode!(fields)

        %{
          id: "id#{n}",
          ord: n,
          occurred_us: n,
          fields: fields,
          bytes: text,
          full_bytes: byte_size(text),
          kind: "desktop.accessibility",
          representation: "desktop.measured"
        }
      end

    rows =
      Enum.map(
        entries,
        &[&1.ord, &1.id, &1.kind, "native", &1.representation, &1.occurred_us, &1.ord, "window"]
      )

    measured = %{"coverage" => "observed_members", "features" => WorkingContext.features(rows)}

    packet =
      WorkingContext.packet("m", entries)
      |> WorkingContext.with_tasks(Enum.map(entries, & &1.id), [])
      |> WorkingContext.with_measurements(measured)

    assert packet.model["purpose"] == "interpret_buttons"
    [first, _, _, _] = events = packet.model["events"]

    assert %{"properties" => %{"queued" => %{"const" => []}, "retry" => %{"oneOf" => _}}} =
             CognitiveProposal.button_schema(Enum.take(events, 3))

    assert %{"properties" => %{"queued" => %{"const" => []}, "retry" => %{"const" => []}}} =
             CognitiveProposal.button_schema([first])

    refute JSON.encode!(packet.model) =~ "private-"
    refute JSON.encode!(packet.model) =~ "retry"
    answer = %{"retry" => ~w(e1 e2 e3), "queued" => ~w(e3 e4)}
    assert {:rule, ^answer} = Jarvis.Core.ContinuousWork.plan(packet)

    assert {:ok,
            %{
              "changes" => [
                %{"value" => "retry", "relation" => "retry"},
                %{"field" => "activity", "relation" => "queued"}
              ]
            }} =
             CognitiveProposal.validate(answer, packet)

    assert {:ok, %{"changes" => []}} =
             CognitiveProposal.validate(%{"retry" => [], "queued" => []}, packet)

    # Only the acknowledgement is new. Do not reject it for including
    # the previous retry as context, and do not assert that retry again.
    previous = %{evidence: ["e3"], retry_original: "id3"}
    split = %{packet | primary_refs: ["e4"], candidates: %{"t1" => previous}}

    for response <- [answer, %{answer | "retry" => []}] do
      assert {:ok,
              %{
                "changes" => [
                  %{"subject_ref" => "t1", "relation" => "queued", "refs" => ~w(e3 e4)}
                ]
              }} =
               CognitiveProposal.validate(response, split)
    end

    for candidates <- [
          %{},
          %{"t1" => %{previous | retry_original: "id1"}},
          %{"t1" => previous, "t2" => previous}
        ] do
      assert {:ok, %{"changes" => [%{"subject_ref" => "new1"}]}} =
               CognitiveProposal.validate(answer, %{split | candidates: candidates})
    end

    for bad <- [
          Map.put(answer, "completion", true),
          %{answer | "queued" => ~w(e1 e4)},
          %{answer | "retry" => ~w(e1 e2 e1)},
          %{"changes" => [], "links" => [], "alternatives" => [], "questions" => []}
        ] do
      assert {:error, :unsupported_proposal} = CognitiveProposal.validate(bad, packet)
    end

    assert {:error, :unsupported_proposal} =
             CognitiveProposal.validate(answer, %{packet | relations: []})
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
