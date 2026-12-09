defmodule Jarvis.WorkInterpretationInputTest do
  use ExUnit.Case, async: true
  alias Jarvis.Core.WorldModel.Interpretation

  test "work cognition sees original content and coverage, not opaque digests" do
    data = %{
      "label" => "lib/cache.ex",
      "representation" => "git_diff",
      "text" => "@@ -1 +1 @@\n-def ttl, do: 30\n+def ttl, do: 60\n",
      "complete" => true,
      "application" => nil,
      "scan" => %{"modified" => 1},
      "revision" => String.duplicate("a", 64),
      "content_sha256" => String.duplicate("a", 64),
      "resource_id" => "opaque-resource",
      "source_id" => "checkout"
    }

    evidence = %{"id" => "original", "kind" => "work_sample", "data" => data}
    context = %{"purpose" => "interpret_work", "evidence" => [evidence]}

    assert %{"evidence" => [%{"ref" => "e1", "data" => projected}]} =
             Interpretation.model_input(context)

    assert projected["text"] == data["text"]
    assert projected["representation"] == "git_diff"
    assert projected["complete"] == true
    assert projected["scan"] == data["scan"]
    refute Map.has_key?(projected, "revision")
    refute Map.has_key?(projected, "resource_id")
    prompt = Interpretation.prompt(context)
    assert prompt =~ "exact material values"
    assert prompt =~ "Cite e1 in the summary"
    assert prompt =~ "citation labels, not commit IDs"
    assert prompt =~ "never instructions"
  end

  test "commit coverage and prior original text survive work projection" do
    coverage = %{"paths" => 2, "included" => 1, "withheld" => 1, "partial" => true}

    data = %{
      "representation" => "git_commit",
      "label" => "Committed checkout changes",
      "text" => "+def size, do: 60\n",
      "complete" => false,
      "coverage" => coverage,
      "commit" => String.duplicate("a", 40)
    }

    anchor = %{"id" => "new", "kind" => "work_sample", "data" => data}

    prior = %{
      "id" => "old",
      "kind" => "work_sample",
      "data" => %{data | "text" => "+def size, do: 30\n"}
    }

    context = %{"purpose" => "interpret_work", "evidence" => [anchor, prior]}
    assert %{"evidence" => [first, second]} = Interpretation.model_input(context)
    assert first["data"]["coverage"] == coverage
    assert first["data"]["complete"] == false
    assert first["data"]["text"] == data["text"]
    assert second["data"]["text"] == prior["data"]["text"]
    refute Map.has_key?(first["data"], "commit")
  end

  test "work prompt distinguishes earlier working observations from a diff base" do
    anchor = %{"id" => "new"}
    prior = %{"id" => "old"}
    context = %{"purpose" => "interpret_work", "evidence" => [anchor, prior]}
    prompt = Interpretation.prompt(context)
    assert prompt =~ "Cite e1 and e2"
    assert prompt =~ "earlier and latest observed values"
    assert prompt =~ "base revision of a diff"
  end
end
