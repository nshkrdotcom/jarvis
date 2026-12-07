defmodule Jarvis.SessionReviewTest do
  use ExUnit.Case, async: true
  alias Jarvis.Core.Review
  alias Jarvis.Host.Stream

  test "project setup works while native activity and reviews remain paused" do
    server = start_supervised!({Jarvis, sources: ["desktop"]})

    assert :ok = Jarvis.pause(server)
    assert :ok = Jarvis.enroll_project(server, "work")
    assert Jarvis.snapshot(server).mode == :paused
    assert {:error, :paused} = Jarvis.review(server, "work", nil, :manual)
  end

  test "grouped idle closes a qualified session once and keeps deterministic evidence" do
    clock = start_supervised!({Agent, fn -> 1_700_000_000_000 end})
    read = fn -> Agent.get(clock, & &1) end

    server =
      start_supervised!(
        {Jarvis,
         sources: ["desktop"],
         projects: ["work"],
         clock: read,
         wall_clock: read,
         source_ttl_ms: 120_000}
      )

    assert {:ok, stream} = Stream.open(server, "desktop", "work")
    assert {:ok, stream} = Stream.sample(stream, :active)

    stream =
      Enum.reduce(
        [:active, :active, :idle, :active, :active, :active, :idle, :idle, :idle, :idle],
        stream,
        fn phase, previous ->
          Agent.update(clock, &(&1 + 60_000))
          assert {:ok, next} = Stream.sample(previous, phase)
          next
        end
      )

    assert {:ok, [row]} = Jarvis.review_history(server, "work")
    assert row["phase"] == "closed"
    assert Review.eligible?(row)
    assert {:ok, job} = Jarvis.review(server, "work", nil, :automatic, "Check README")
    assert {:ok, again} = Jarvis.review(server, "work", nil, :automatic)
    assert job["id"] == again["id"]
    assert {:ok, card} = Jarvis.review_card(server, "work")
    assert card["scope"]["session_id"] == row["id"]
    assert card["deterministic"]["insufficient_evidence"]

    assert {:ok, preview} =
             Jarvis.prepare_review_checkpoint(
               server,
               "save-review",
               "work",
               card["revision"],
               "Check README"
             )

    assert {:ok, _} = Jarvis.confirm(server, "save-review", preview.digest)
    assert :ok = Jarvis.forget_session(server, "work", row["id"])
    assert {:ok, []} = Jarvis.review_history(server, "work")
    assert :ok = Stream.close(stream)
  end

  test "reject unknown citations and excessive certainty on sparse evidence" do
    evidence = [
      Review.fact(
        "activity",
        "activity",
        "desktop",
        1_700_000_000_000,
        "observed",
        "Recent activity"
      )
    ]

    value = %{
      "handoff" => "Task unknown",
      "next_step" => "Write a note",
      "insufficient_evidence" => true,
      "facts" => [%{"text" => "Recent activity", "evidence_ids" => ["activity"]}]
    }

    assert {:ok, ^value} = Review.validate_result(value, evidence)

    assert {:error, :invalid_review_result} =
             Review.validate_result(%{value | "insufficient_evidence" => false}, evidence)

    assert {:error, :invalid_review_result} =
             Review.validate_result(
               put_in(value, ["facts"], [%{"text" => "Claim", "evidence_ids" => ["invented"]}]),
               evidence
             )

    assert {:error, :invalid_review_result} =
             Review.validate_result(Map.put(value, "tool_calls", []), evidence)
  end
end
