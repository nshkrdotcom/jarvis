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

  test "work prompt includes exact JSON shape and safe validation feedback" do
    context = %{"purpose" => "interpret_work", "evidence" => [%{"id" => "new"}, %{"id" => "old"}]}
    base = Interpretation.prompt(context)
    assert base =~ ~s("evidence_refs":"e1,e2")
    assert base =~ ~s("hypotheses":[],"questions":[])
    assert base =~ "do not copy its facts"

    assert Interpretation.prompt(context, "invalid_interpretation_anchor") =~
             "Previous summary omitted required citations"

    assert Interpretation.prompt(context, "invalid_interpretation_reference") =~
             "Previous output used invalid citations"

    assert Interpretation.prompt(context, "unrecognized private message") == base
  end

  test "checkout validation failure retries the identical context once, not indefinitely" do
    alias Jarvis.Core.Ledger
    alias Jarvis.Core.WorldModel.Knowledge

    now = 1_700_000_000_000
    text = "def retry_limit, do: 3"
    digest = Base.encode16(:crypto.hash(:sha256, text), case: :lower)

    sample = %{
      "application" => nil,
      "resource_id" => "resource",
      "label" => "lib/work.ex",
      "text" => text,
      "revision" => digest,
      "representation" => "file_excerpt",
      "complete" => true,
      "content_sha256" => digest,
      "scan" => %{
        "branch" => "main",
        "modified" => 1,
        "staged" => 0,
        "untracked" => 0,
        "conflicted" => 0
      }
    }

    route = %Jarvis.Cognition.Route{
      id: "mock",
      mode: :test,
      destination: "fixture",
      account: "fixture",
      qualified?: true,
      structured?: true,
      client:
        Inference.Client.new!(
          adapter: Inference.Adapters.Mock,
          model: "fixture",
          adapter_opts: [
            response_object: %{
              "summary" => %{"text" => "Observed value.", "evidence_refs" => "e1"},
              "hypotheses" => [],
              "questions" => []
            }
          ]
        )
    }

    ledger =
      Ledger.new()
      |> Ledger.enroll("work")
      |> Knowledge.record_work("work", sample, "checkout", now)

    [anchor] = ledger["work_samples"]
    context = Knowledge.work_context(anchor, ledger)
    id = context["id"]
    assert {:ok, running} = Knowledge.start(ledger, context, route, now)
    failed = Knowledge.settle(running, id, "failed", :invalid_interpretation_reference, now + 1)
    assert Knowledge.checkout_retry_pending?(failed["world_knowledge"][id])
    assert is_nil(Knowledge.checkout_candidate(failed, anchor, route, now + 10_000))
    assert Knowledge.checkout_candidate(failed, anchor, route, now + 10_001) == context
    assert {:ok, retry} = Knowledge.start(failed, context, route, now + 10_001)
    assert retry["world_knowledge"][id]["attempts"] == 2
    assert Ledger.valid?(retry)

    terminal =
      Knowledge.settle(retry, id, "failed", :invalid_interpretation_reference, now + 10_002)

    refute Knowledge.checkout_retry_pending?(terminal["world_knowledge"][id])
    assert is_nil(Knowledge.checkout_candidate(terminal, anchor, route, now + 100_000))
    assert Ledger.valid?(terminal)

    permanent = Knowledge.settle(running, id, "failed", :context_limit, now + 1)
    refute Knowledge.checkout_retry_pending?(permanent["world_knowledge"][id])
  end
end
