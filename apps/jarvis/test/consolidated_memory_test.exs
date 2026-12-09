defmodule Jarvis.ConsolidatedMemoryTest do
  use ExUnit.Case, async: true
  alias Jarvis.{Contract, Observation}
  alias Jarvis.Core.Ledger

  alias Jarvis.Core.WorldModel.{
    CheckoutWorkspace,
    Investigation,
    Knowledge,
    OlderHistory,
    WorkMemory
  }

  @now 1_700_000_000_000
  @a String.duplicate("a", 40)
  @b String.duplicate("b", 40)
  @c String.duplicate("c", 40)
  @facts %{
    "branch" => "main",
    "staged" => 0,
    "modified" => 0,
    "untracked" => 0,
    "conflicted" => 0
  }
  defp hash(text), do: Base.encode16(:crypto.hash(:sha256, text), case: :lower)

  defp sample(
         commit,
         parent,
         text \\ "Resource: policy.ex\n+def limit, do: 7\n",
         complete \\ true
       ) do
    %{
      "application" => nil,
      "resource_id" => "history",
      "label" => "Committed checkout changes",
      "revision" => hash(text),
      "text" => text,
      "scan" => @facts,
      "representation" => "git_commit",
      "complete" => complete,
      "content_sha256" => hash(text),
      "commit" => commit,
      "parent" => parent,
      "coverage" => %{
        "paths" => 1,
        "included" => 1,
        "withheld" => 0,
        "partial" => not complete,
        "offset" => 0,
        "examined" => 1,
        "remaining" => 0
      }
    }
  end

  test "reverse history preserves frontier, validates exact cursor, and stops at root and forgetting" do
    ledger = Ledger.new() |> Ledger.enroll("work")

    assert {:ok, ledger} =
             Knowledge.record_commit(ledger, "work", sample(@c, @b), "checkout", nil, @now)

    assert %{"state" => "pending", "child" => @c, "next" => @b} =
             OlderHistory.position(ledger, "work")

    assert {:error, :older_history_changed} =
             OlderHistory.admit(ledger, "work", @c, @a, sample(@b, @a), "checkout", @now + 1)

    assert {:ok, ledger} =
             OlderHistory.admit(ledger, "work", @c, @c, sample(@b, @a), "checkout", @now + 1)

    assert {:ok, ledger} =
             OlderHistory.admit(ledger, "work", @c, @b, sample(@a, nil), "checkout", @now + 2)

    assert ledger["checkout_frontiers"]["work"] == @c
    assert OlderHistory.position(ledger, "work")["state"] == "complete"
    assert Ledger.valid?(ledger)
    forgotten = put_in(ledger, ["checkout_older", "work"], OlderHistory.forgotten())

    assert OlderHistory.position(OlderHistory.reconcile(forgotten, "work"), "work")["state"] ==
             "forgotten"
  end

  test "investigation validates fragment identity and preserves progress independently of frontier" do
    ledger = Ledger.new() |> Ledger.enroll("work")

    assert {:ok, ledger} =
             Knowledge.record_commit(
               ledger,
               "work",
               sample(@c, @b, "Resource: policy.ex\n+prefix\n[omitted]\n+suffix\n", false),
               "checkout",
               nil,
               @now
             )

    request = Investigation.next(ledger, "work")
    assert request["label"] == "policy.ex"
    text = "+def limit, do: 37\n"

    fragment = %{
      "application" => nil,
      "resource_id" => hash(request["id"] <> ":0"),
      "label" => request["label"],
      "revision" => hash(text),
      "text" => text,
      "scan" => @facts,
      "representation" => "git_context",
      "complete" => true,
      "content_sha256" => hash(text),
      "anchor_id" => request["anchor"],
      "request_id" => request["id"],
      "commit" => @c,
      "offset" => 0,
      "total_bytes" => byte_size(text)
    }

    data = %{
      project_id: "work",
      previous: @c,
      request_id: request["id"],
      sample: fragment,
      reason: nil
    }

    assert Investigation.observation?(data)

    assert {:error, :investigation_changed} =
             Investigation.admit(
               ledger,
               put_in(data, [:sample, "resource_id"], "other"),
               "checkout",
               @now + 1
             )

    assert {:ok, next} = Investigation.admit(ledger, data, "checkout", @now + 1)
    assert Investigation.next(next, "work") == nil
    assert Investigation.status(next, "work")["complete"] == 1
    assert Ledger.valid?(next)
    assert next["checkout_frontiers"]["work"] == @c

    [fragment_row, original] = next["work_samples"]
    assert fragment_row["data"]["representation"] == "git_context"
    assert fragment_row["data"]["anchor_id"] == original["id"]
    assert Knowledge.checkout_attention_priority(next, original) == 1
    assert Knowledge.checkout_attention_priority(next, fragment_row) == 2

    changed = put_in(next, ["checkout_frontiers", "work"], @b)
    assert Knowledge.checkout_attention_priority(changed, original) == 3
    assert Knowledge.checkout_attention_priority(changed, fragment_row) == 3
  end

  test "first working observation, duplicate polling and clean epoch use boolean deduplication" do
    ledger = Ledger.new() |> Ledger.enroll("work")
    text = "+def limit, do: 7\n"
    digest = hash(text)

    working = %{
      "application" => nil,
      "resource_id" => "resource",
      "label" => "policy.ex",
      "revision" => digest,
      "text" => text,
      "scan" => @facts,
      "representation" => "git_diff",
      "complete" => true,
      "content_sha256" => digest
    }

    assert {:ok, first} =
             Knowledge.record_checkout_work(ledger, "work", working, "checkout", @now)

    assert length(first["work_samples"]) == 1

    assert {:ok, ^first} =
             Knowledge.record_checkout_work(first, "work", working, "checkout", @now + 1)

    clean =
      CheckoutWorkspace.admit(
        first,
        %{project_id: "work", head: @c, resources: [], complete: true},
        @now + 2
      )

    assert {:ok, repeated} =
             Knowledge.record_checkout_work(clean, "work", working, "checkout", @now + 3)

    assert length(repeated["work_samples"]) == 2
    assert Ledger.valid?(repeated)

    assert {:ok, ^repeated} =
             Knowledge.record_checkout_work(repeated, "work", working, "checkout", @now + 4)
  end

  test "scope, citations, temporal filtering and clean epoch are explicit" do
    ledger = Ledger.new() |> Ledger.enroll("work")

    assert {:ok, ledger} =
             Knowledge.record_commit(ledger, "work", sample(@c, @b), "checkout", nil, @now)

    [row] = ledger["work_samples"]
    packet = WorkMemory.select([row], [], %{}, "policy limit")

    assert {:ok, %{"citations" => [%{"id" => id}]}} =
             WorkMemory.answer(packet, %{"answer" => "Limit 7", "evidence_refs" => ["e1"]})

    assert id == row["id"]

    assert {:error, :invalid_work_answer} =
             WorkMemory.answer(packet, %{"answer" => "Limit 7", "evidence_refs" => ["e99"]})

    assert WorkMemory.time_filter([row], "today", @now + 86_400_000) == []
    assert WorkMemory.time_filter([row], "yesterday", @now + 86_400_000) == [row]
    manifest = %{project_id: "work", head: @c, resources: [], complete: true}
    ledger = CheckoutWorkspace.admit(ledger, manifest, @now + 1)
    assert CheckoutWorkspace.repeat_after_clean?(ledger, "work", row)

    assert :ok =
             Observation.validate(%Observation{
               source_id: "checkout",
               generation: "generation",
               sequence: 1,
               kind: :checkout_manifest,
               data: manifest
             })

    server =
      start_supervised!(
        {Jarvis, [sources: ["checkout"], checkout_source: "checkout", projects: ["work"]]}
      )

    assert {:error, _} = Jarvis.memory_page(server, "work")
    assert :ok = Jarvis.configure_checkout(server, ["work"])
    assert {:ok, %{"records" => []}} = Jarvis.memory_page(server, "work")
    assert :ok = Jarvis.pause(server)
    assert {:error, :paused} = Jarvis.memory_page(server, "work")
    assert Contract.id?(row["id"])
  end

  test "work answer schema enumerates whole citation groups without exposing original IDs" do
    packet =
      for i <- 1..7 do
        %{
          "ref" => "e#{i}",
          "id" => "original-#{i}",
          "interpretation_id" => "comment-#{i}",
          "observed_at_ms" => @now + 8 - i,
          "text" => "Observation #{i}",
          "correction" => "User correction"
        }
      end

    schema = WorkMemory.answer_schema(packet)
    assert %{"type" => "string", "enum" => groups} = get_in(schema, ~w(properties evidence_refs))
    assert length(groups) == 127
    assert length(Enum.uniq(groups)) == 127
    assert "e1,e3,e7" in groups
    refute "e7,e1" in groups
    refute "" in groups
    input = WorkMemory.answer_input("What happened?", packet, "Previous question")
    assert Enum.map(input["evidence"], & &1["ref"]) == Enum.reverse(Enum.map(packet, & &1["ref"]))
    refute JSON.encode!(input) =~ "original-"
    refute JSON.encode!(input) =~ "comment-"
    assert Enum.all?(input["evidence"], &(&1["correction"] == "User correction"))
    assert input["previous_question"] == "Previous question"
    assert WorkMemory.answer_prompt(packet, nil) =~ "not an array"
    assert WorkMemory.answer_prompt(packet, :invalid_work_answer) =~ "previous response failed"

    for group <- groups do
      assert {{:ok, answer}, %{check: :ok, group_allowed: true}} =
               WorkMemory.answer_with_metadata(packet, %{
                 "answer" => "Grounded observation.",
                 "evidence_refs" => group
               })

      assert Enum.map(answer["citations"], & &1["ref"]) == String.split(group, ",")

      assert Enum.all?(
               answer["citations"],
               &(&1["id"] in Enum.map(packet, fn row -> row["id"] end))
             )
    end

    assert {:ok, %{"citations" => [%{"id" => "original-1"}, %{"id" => "original-7"}]}} =
             WorkMemory.answer(packet, %{
               "answer" => "Legacy exact array.",
               "evidence_refs" => ["e7", "e1"]
             })
  end

  test "work answer validation rejects invented and malformed references with metadata only" do
    packet = [%{"ref" => "e1", "id" => "original-1"}, %{"ref" => "e2", "id" => "original-2"}]

    for {raw, check} <- [
          {"e1,e99", :unknown_citations},
          {"e1,e1", :duplicate_citations},
          {"e2,e1", :invalid_citation_group},
          {"e1, e2", :unknown_citations},
          {[], :empty_citations},
          {nil, :invalid_citation_shape},
          {["e1", %{"ref" => "e2"}], :unknown_citations},
          {String.duplicate("e", 129), :invalid_citation_shape}
        ] do
      assert {{:error, :invalid_work_answer}, %{check: ^check}} =
               WorkMemory.answer_with_metadata(packet, %{
                 "answer" => "PRIVATE-MARKER",
                 "evidence_refs" => raw
               })
    end

    assert {{:error, :invalid_work_answer}, metadata} =
             WorkMemory.answer_with_metadata(packet, %{
               "answer" => "PRIVATE-MARKER",
               "evidence_refs" => "e2,PRIVATE-MARKER"
             })

    assert %{
             check: :unknown_citations,
             returned_ref_mask: 2,
             unknown_ref_count: 1,
             group_allowed: false
           } = metadata

    refute inspect(metadata) =~ "PRIVATE-MARKER"

    for text <- ["", "  ", String.duplicate("a", 3001), <<0>>, 1] do
      assert {{:error, :invalid_work_answer}, %{check: :invalid_answer_text}} =
               WorkMemory.answer_with_metadata(packet, %{
                 "answer" => text,
                 "evidence_refs" => "e1"
               })
    end

    assert {{:error, :invalid_work_answer}, %{check: :invalid_answer_shape}} =
             WorkMemory.answer_with_metadata(packet, %{
               "answer" => "Valid text",
               "evidence_refs" => "e1",
               "extra" => true
             })
  end

  test "work answer recovery is bounded to one validation retry without retrying tool calls" do
    assert {:ok, :accepted} =
             WorkMemory.retry_answer(fn
               1, nil ->
                 send(self(), :first)
                 {:error, :invalid_work_answer}

               2, :invalid_work_answer ->
                 send(self(), :second)
                 {:ok, :accepted}
             end)

    assert_received :first
    assert_received :second

    assert {:error, :invalid_work_answer_json} =
             WorkMemory.retry_answer(fn attempt, _ ->
               send(self(), {:attempt, attempt})
               {:error, :invalid_work_answer_json}
             end)

    assert_received {:attempt, 1}
    assert_received {:attempt, 2}
    refute_received {:attempt, 3}

    for reason <- [
          :unexpected_tool_calls,
          :remote_endpoint_disallowed,
          :work_answer_provider_error
        ] do
      assert {:error, ^reason} = WorkMemory.retry_answer(fn 1, nil -> {:error, reason} end)
    end
  end
end
