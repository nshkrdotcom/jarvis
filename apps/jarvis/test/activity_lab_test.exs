defmodule Jarvis.Core.ActivityLabTest do
  use ExUnit.Case, async: true
  alias Jarvis.Core.ActivityLab, as: Lab

  defp row(seq, kind, extra \\ %{}) do
    Map.merge(
      %{
        origin: :simulated,
        recording: "fiction",
        seq: seq,
        last_seq: seq,
        utc_us: seq * 1000,
        mono_us: seq * 1000,
        kind: kind,
        subject: "document"
      },
      extra
    )
  end

  defp mouse(seq, extra \\ %{}) do
    row(
      seq,
      :mouse,
      Map.merge(
        %{
          origin: :measured,
          recording: "real",
          subject: 1,
          foreground: 1,
          pointer: 1,
          device: 1,
          flags: 0,
          buttons: 0,
          wheel: 0,
          valid: 1,
          x: seq,
          y: -seq,
          dx: 1,
          dy: -1
        },
        extra
      )
    )
  end

  defp packet(rows) do
    {[p], []} = Lab.packets(rows)
    assert Lab.valid_packet?(p)
    p
  end

  defp proposal(fields, refs, subject \\ "simulated", uncertainty \\ []) do
    claim =
      Map.merge(
        %{
          "subject" => subject,
          "activity" => "unknown",
          "stage" => "unknown",
          "outcome" => "unknown",
          "objective" => "",
          "change" => "",
          "next_question" => "",
          "uncertainty" => uncertainty,
          "support" =>
            Map.merge(
              Map.new(~w(activity stage outcome objective change next_question), &{&1, []}),
              refs
            )
        },
        fields
      )

    %{"interpretations" => [claim]}
  end

  test "movement reduction preserves boundaries and rejects invalid positions" do
    [span] = Lab.append(Lab.append([], mouse(1)), mouse(2))
    assert span.count == 2 and span.seq == 1 and span.last_seq == 2
    assert span.displacement == [2, -2] and span.bounds == [1, -2, 2, -1]
    assert [%{kind: :mouse}, ^span] = Lab.append([span], mouse(3, %{buttons: 1}))
    assert [%{kind: :mouse}, ^span] = Lab.append([span], mouse(3, %{valid: 0}))
    assert [%{kind: :mouse}, ^span] = Lab.append([span], mouse(3, %{wheel: 120}))
    assert Lab.material?(row(3, :interruption))
    assert Lab.material?(row(4, :resume))
    assert [%{kind: :movement}, ^span] = Lab.append([span], mouse(3, %{mono_us: 50_001}))
  end

  test "measured movement alone cannot establish reading or task progress" do
    p = packet([mouse(1)])
    props = Lab.schema(p)["properties"]["interpretations"]["properties"]["measured"]["properties"]
    assert props["activity"]["enum"] == ["unknown"]
    assert props["stage"]["enum"] == ["unknown"]

    assert {:error, :unsupported} =
             Lab.validate(
               p,
               proposal(%{"activity" => "reading"}, %{"activity" => ["r1"]}, "measured")
             )

    click = packet([mouse(1, %{buttons: 1})])

    click_props =
      Lab.schema(click)["properties"]["interpretations"]["properties"]["measured"]["properties"]

    assert "navigation:r1" in click_props["activity"]["enum"]
  end

  test "source sequence remains authoritative across wall changes and mixed origins" do
    r1 = row(1, :key, %{utc_us: 10})
    r2 = row(2, :edit, %{utc_us: 1})
    rows = Lab.order([r2, mouse(1), r1])
    assert Enum.filter(rows, &(&1.origin == :simulated)) == [r1, r2]
  end

  test "oversized observations have explicit ranges and packets keep complete operations" do
    oversized = row(1, :edit, %{text: String.duplicate("a", 24_001)})
    {[], [omitted]} = Lab.packets([oversized])
    assert omitted.first_seq == 1 and omitted.reason == :oversized_observation

    rows =
      Enum.map(2..201, fn seq ->
        row(seq, :edit, %{operation_id: div(seq, 4), story: 1, text: String.duplicate("x", 100)})
      end)

    {packets, []} = Lab.packets(rows)
    assert length(packets) > 1
    assert Enum.all?(packets, &Lab.valid_packet?/1)

    operations =
      Enum.flat_map(packets, fn p ->
        p.rows |> Map.values() |> Enum.map(& &1.operation_id) |> Enum.uniq()
      end)

    assert Enum.uniq(operations) == operations
  end

  test "repeated authority metadata fits without losing rows or source clocks" do
    rows =
      Enum.map(1..96, fn seq ->
        row(seq, :edit, %{
          recording: "0123456789abcdef0123456789abcdef",
          subject: "fictional-document-3",
          document: "fictional-document-3",
          story: 3,
          version: 1,
          operation_id: seq,
          text: "x",
          selection: [seq - 1, seq - 1],
          document_length: seq,
          due_us: seq * 100_000,
          drift_us: 1000,
          utc_us: 1_797_372_000_000_000 + seq * 100_000,
          mono_us: seq * 100_000
        })
      end)

    p = packet(rows)
    assert byte_size(p.json) <= Lab.budget()
    assert Enum.map(p.order, &p.rows[&1]) == rows
    assert byte_size(JSON.encode!(rows)) > Lab.budget()

    encoded = JSON.decode!(p.json)

    expanded =
      Enum.map(encoded["observations"], fn item ->
        Map.merge(encoded["shared"][item["group"]], Map.delete(item, "group"))
      end)

    original = Enum.zip_with(rows, p.order, &Map.put(&1, :ref, &2))
    assert expanded == JSON.decode!(JSON.encode!(original))

    generation = JSON.decode!(Lab.model_input(p))
    first = hd(generation["observations"])
    first = Map.merge(generation["shared"][first["group"]] || %{}, first)
    assert first["time_us"] == 0 and first["source_us"] == 0
    refute Map.has_key?(first, "due_us")
    refute Map.has_key?(first, "utc_us")
  end

  test "submission does not prove completion; a later independent response does" do
    p = packet([row(1, :submit), row(2, :response, %{response: :success})])

    complete =
      proposal(%{"stage" => "completed", "outcome" => "observed_success"}, %{
        "stage" => ~w(r1 r2),
        "outcome" => ~w(r1 r2)
      })

    assert {:ok, %{provenance: :experimental} = accepted} = Lab.validate(p, complete)
    assert Lab.completion_count(p) == 1

    assert JSON.decode!(Lab.model_input(p))["terminal_evidence"]["simulated"] == %{
             "latest" => "r2",
             "pairs" => [%{"submit" => "r1", "response" => "r2", "observed" => "success"}]
           }

    answer =
      Map.put(accepted, :evidence_scope, %{"simulated" => %{included: p.order, excluded: []}})

    assert Lab.terminal_review(p, answer) == %{offered: 1, matched: 1}
    unclaimed = put_in(answer, [:interpretations, Access.at(0), "outcome"], "unknown")
    assert Lab.terminal_review(p, unclaimed) == %{offered: 1, matched: 0}
    incomplete = packet([row(1, :submit)])
    assert {:error, :unsupported} = Lab.validate(incomplete, complete)

    properties =
      Lab.schema(p)["properties"]["interpretations"]["properties"]["simulated"]["properties"]

    assert "completed:r1:r2" in properties["stage"]["enum"]
    assert "observed_success:r1:r2" in properties["outcome"]["enum"]
    refute "observed_failure:r1:r2" in properties["outcome"]["enum"]
    assert properties["stage"]["enum"] == ["completed:r1:r2", "unknown"]
    assert properties["outcome"]["enum"] == ["observed_success:r1:r2", "unknown"]

    assert Lab.terminal_facts(Enum.map(p.order, &{&1, p.rows[&1]})) == [
             %{submit: "r1", response: "r2", observed: :success}
           ]

    retried = packet([row(1, :submit), row(2, :response, %{response: :success}), row(3, :submit)])

    retry_props =
      Lab.schema(retried)["properties"]["interpretations"]["properties"]["simulated"][
        "properties"
      ]

    assert retry_props["stage"]["enum"] == ["attempted:r3", "unknown"]
    assert retry_props["outcome"]["enum"] == ["submitted:r3", "unknown"]

    cancelled = packet([row(1, :submit), row(2, :cancel)])

    cancel_props =
      Lab.schema(cancelled)["properties"]["interpretations"]["properties"]["simulated"][
        "properties"
      ]

    assert cancel_props["stage"]["enum"] == ["abandoned:r2", "unknown"]
    assert cancel_props["outcome"]["enum"] == ["cancelled:r2", "unknown"]

    unpaired = packet([row(1, :response, %{response: :failure})])

    unpaired_props =
      Lab.schema(unpaired)["properties"]["interpretations"]["properties"]["simulated"][
        "properties"
      ]

    assert unpaired_props["stage"]["enum"] == ["unknown"]
    assert unpaired_props["outcome"]["enum"] == ["unknown"]

    refute match?(
             {:ok, _},
             Lab.validate(
               p,
               proposal(%{"outcome" => "observed_failure"}, %{"outcome" => ~w(r1 r2)})
             )
           )

    mixed = packet([row(1, :submit), mouse(2)])

    assert {:error, :unsupported} =
             Lab.validate(
               mixed,
               proposal(%{"stage" => "attempted"}, %{"stage" => ~w(r1 r2)}, "simulated", [
                 "mixed_timelines"
               ])
             )
  end

  test "completion cannot bypass cancellation, reuse a response, or cite another operation" do
    cancelled =
      packet([row(1, :submit), row(2, :cancel), row(3, :response, %{response: :success})])

    forged = proposal(%{"stage" => "completed"}, %{"stage" => ~w(r1 r3)})

    assert {{:error, :unsupported}, %{check: :evidence_chronology}} =
             Lab.validate_with_metadata(cancelled, forged)

    refute Lab.complete_operation?(cancelled)

    duplicate =
      packet([
        row(1, :submit),
        row(2, :response, %{response: :success}),
        row(3, :response, %{response: :success})
      ])

    assert Lab.complete_operation?(duplicate)

    assert {{:error, :unsupported}, %{check: :evidence_chronology}} =
             Lab.validate_with_metadata(duplicate, forged)

    two =
      packet([
        row(1, :submit),
        row(2, :response, %{response: :success}),
        row(3, :submit),
        row(4, :response, %{response: :failure})
      ])

    conflict =
      proposal(
        %{"stage" => "completed", "outcome" => "observed_failure"},
        %{"stage" => ~w(r1 r2), "outcome" => ~w(r3 r4)}
      )

    assert {{:error, :unsupported}, %{check: :evidence_chronology}} =
             Lab.validate_with_metadata(two, conflict)

    old_submit = proposal(%{"stage" => "completed"}, %{"stage" => ~w(r1 r4)})

    assert {{:error, :unsupported}, %{check: :evidence_chronology}} =
             Lab.validate_with_metadata(two, old_submit)

    current =
      proposal(
        %{"stage" => "completed", "outcome" => "observed_failure"},
        %{"stage" => ~w(r3 r4), "outcome" => ~w(r3 r4)}
      )

    assert {:ok, _} = Lab.validate(two, current)
  end

  test "prior is not a citation, and fictional private strings cannot pass" do
    p = packet([row(1, :edit, %{text: "LAB_CANARY_71D7"})])

    assert {:error, :disclosure} =
             Lab.validate(
               p,
               proposal(%{"objective" => "LAB_CANARY_71D7"}, %{"objective" => ["r1"]})
             )

    assert {:error, :unsupported} =
             Lab.validate(
               p,
               proposal(%{"objective" => "revise note"}, %{"objective" => ["prior"]})
             )

    assert {:ok, _} = Lab.validate(p, proposal(%{}, %{}))
    refute Lab.valid_packet?(%{p | json: "[]"})
  end

  test "measured labels are private context but not generation input or permitted prose" do
    p = packet([mouse(1, %{title: "private measured window", app: "private application"})])
    assert p.rows["r1"].title == "private measured window"
    refute Lab.model_input(p) =~ "private measured window"
    refute Lab.model_input(p) =~ "private application"

    assert {{:error, :disclosure}, %{check: :measured_excerpt}} =
             Lab.validate_with_metadata(
               p,
               proposal(
                 %{"next_question" => "private application"},
                 %{"next_question" => ["r1"]},
                 "measured"
               )
             )

    secret = packet([row(1, :edit, %{text: "ordinary fictional passage"})])

    assert {{:error, :disclosure}, %{check: :simulated_excerpt}} =
             Lab.validate_with_metadata(
               secret,
               proposal(%{"objective" => "ordinary fictional passage"}, %{"objective" => ["r1"]})
             )
  end

  test "a gap prevents completion and byte splitting preserves actual paired operations" do
    gap = packet([row(1, :submit), row(2, :gap), row(3, :response, %{response: :success})])
    refute Lab.complete_operation?(gap)

    assert {{:error, :unsupported}, %{check: :evidence_chronology}} =
             Lab.validate_with_metadata(
               gap,
               proposal(%{"stage" => "completed"}, %{"stage" => ~w(r1 r3)}, "simulated", [
                 "incomplete_coverage"
               ])
             )

    rows = [
      row(1, :edit, %{text: String.duplicate("a", 20_000), operation_id: 1}),
      row(2, :submit, %{operation_id: 2}),
      row(3, :response, %{response: :success, operation_id: 3, text: String.duplicate("b", 5_000)})
    ]

    {packets, []} = Lab.packets(rows)
    assert length(packets) == 2
    assert Lab.complete_operation?(List.last(packets))
    assert Enum.all?(packets, &Lab.valid_packet?/1)
  end

  test "model schema fixes one slot per present origin and validates the original evidence" do
    p = packet([row(1, :edit)])
    slots = Lab.schema(p)["properties"]["interpretations"]
    assert slots["type"] == "object"
    assert slots["required"] == ["simulated"]
    assert Map.keys(slots["properties"]) == ["simulated"]
    props = slots["properties"]["simulated"]["properties"]
    refute Map.has_key?(props, "subject")
    assert props["activity"]["type"] == "string"
    assert props["activity"]["enum"] == ["editing:r1", "unknown"]
    assert props["uncertainty"]["items"]["enum"] == ~w(missing_result ambiguous limited_evidence)

    %{"interpretations" => [claim]} =
      proposal(%{"activity" => "editing"}, %{"activity" => ["r1"]})

    value =
      claim
      |> Map.delete("subject")
      |> Map.put("activity", "editing:r1")
      |> Map.update!("support", &Map.take(&1, ~w(objective change next_question)))

    generated = %{"interpretations" => %{"simulated" => value}}

    assert {{:ok, %{interpretations: [^claim]}}, %{check: :accepted}} =
             Lab.validate_generated_with_metadata(p, generated)

    mixed = packet([row(1, :edit), mouse(2), row(3, :gap)])
    mixed_slots = Lab.schema(mixed)["properties"]["interpretations"]
    assert mixed_slots["required"] == ["measured", "simulated"]

    assert {{:error, :invalid_schema}, %{check: :origin_slots}} =
             Lab.validate_generated_with_metadata(mixed, generated)

    %{"interpretations" => [measured]} = proposal(%{}, %{}, "measured", ["limited_evidence"])

    generated_mixed = %{
      "interpretations" => %{
        "measured" =>
          measured
          |> Map.delete("subject")
          |> Map.update!("support", &Map.take(&1, ~w(objective change next_question))),
        "simulated" => value
      }
    }

    assert {{:ok, %{interpretations: [real, fictional]}}, %{check: :accepted}} =
             Lab.validate_generated_with_metadata(mixed, generated_mixed)

    assert real["uncertainty"] == ~w(limited_evidence incomplete_coverage mixed_timelines)
    assert fictional["uncertainty"] == ~w(incomplete_coverage mixed_timelines)
    assert fictional["support"] == claim["support"]
    assert {:error, :unsupported} = Lab.validate(mixed, %{"interpretations" => [measured, claim]})

    unsupported =
      put_in(generated_mixed, ["interpretations", "simulated", "activity"], "reading:r1")

    assert {{:error, :invalid_schema}, %{check: :category_choice}} =
             Lab.validate_generated_with_metadata(mixed, unsupported)

    canonical_unsupported = Map.put(fictional, "activity", "reading")

    assert {{:error, :unsupported}, %{check: :activity_support}} =
             Lab.validate_with_metadata(mixed, %{
               "interpretations" => [real, canonical_unsupported]
             })

    invalid =
      put_in(generated_mixed, ["interpretations", "measured", "uncertainty"], ["mixed_timelines"])

    assert {{:error, :invalid_schema}, %{check: :model_uncertainty}} =
             Lab.validate_generated_with_metadata(mixed, invalid)

    assert {{:error, :invalid_schema}, %{check: :origin_slots}} =
             Lab.validate_generated_with_metadata(p, %{"interpretations" => [claim, claim]})

    separate = packet([row(1, :edit), row(2, :submit, %{subject: "other"})])

    properties =
      Lab.schema(separate)["properties"]["interpretations"]["properties"]["simulated"][
        "properties"
      ]

    assert properties["activity"]["enum"] == ["attempted_action:r2", "unknown"]
    assert Lab.scope_counts(separate) == %{included: 1, withheld: 1}
    assert JSON.decode!(Lab.model_input(separate))["other_subject_rows"] == %{"simulated" => 1}

    scoped =
      put_in(generated, ["interpretations", "simulated", "activity"], "attempted_action:r2")

    assert {{:ok, %{interpretations: [accepted], evidence_scope: %{"simulated" => scope}}},
            %{check: :accepted}} =
             Lab.validate_generated_with_metadata(separate, scoped)

    assert accepted["uncertainty"] == ["limited_evidence"]
    assert scope == %{included: ["r2"], excluded: ["r1"]}

    cross_subject =
      put_in(scoped, ["interpretations", "simulated", "support", "next_question"], ["r1"])

    assert {{:error, :invalid_schema}, %{check: :evidence_scope}} =
             Lab.validate_generated_with_metadata(separate, cross_subject)
  end

  test "rejection metadata identifies shape failures without returning private values" do
    p = packet([row(1, :edit)])
    secret = String.duplicate("PRIVATE_FIXTURE_CANARY", 20)

    assert {{:error, :invalid_schema}, %{check: :objective_text}} =
             Lab.validate_with_metadata(p, proposal(%{"objective" => secret}, %{}))

    duplicated = proposal(%{}, %{}, "simulated", ["ambiguous", "ambiguous"])

    assert {{:error, :invalid_schema}, %{check: :duplicate_uncertainty}} =
             Lab.validate_with_metadata(p, duplicated)

    assert {{:error, :invalid_schema}, %{check: :support_type}} =
             Lab.validate_with_metadata(p, proposal(%{"support" => nil}, %{}))

    assert {{:ok, %{provenance: :experimental}}, %{check: :accepted}} =
             Lab.validate_with_metadata(p, proposal(%{}, %{}))
  end
end
