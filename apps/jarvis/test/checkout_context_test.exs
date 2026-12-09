defmodule Jarvis.CheckoutContextTest do
  use ExUnit.Case, async: true
  alias Jarvis.{Contract, Cognition.Route}
  alias Jarvis.Core.Ledger
  alias Jarvis.Core.WorldModel.{Interpretation, Knowledge}

  @now 1_700_000_000_000
  @facts %{
    "branch" => "main",
    "modified" => 0,
    "staged" => 0,
    "untracked" => 0,
    "conflicted" => 0
  }
  @first String.duplicate("a", 40)
  @second String.duplicate("b", 40)

  defp sample(resource, label, text, representation) do
    digest = Base.encode16(:crypto.hash(:sha256, text), case: :lower)

    %{
      "application" => nil,
      "resource_id" => resource,
      "label" => label,
      "revision" => digest,
      "text" => text,
      "scan" => @facts,
      "representation" => representation,
      "complete" => true,
      "content_sha256" => digest
    }
  end

  defp commit(revision, parent, path, text) do
    sample(
      "checkout-history",
      "Committed checkout changes",
      "Resource: " <> path <> "\n" <> text,
      "git_commit"
    )
    |> Map.merge(%{
      "commit" => revision,
      "parent" => parent,
      "coverage" => %{"paths" => 1, "included" => 1, "withheld" => 0, "partial" => false}
    })
  end

  defp page(revision, path, offset) do
    commit(revision, nil, path, "+def value, do: 1\n")
    |> Map.put("complete", false)
    |> Map.put("coverage", %{
      "paths" => 2,
      "included" => 1,
      "withheld" => 0,
      "partial" => true,
      "offset" => offset,
      "examined" => 1,
      "remaining" => 1 - offset
    })
  end

  defp append(ledger, sample, at) do
    assert Jarvis.Observation.work_sample?(sample)
    ledger = Knowledge.record_work(ledger, "work", sample, "checkout", at)
    [row | _] = ledger["work_samples"]
    {ledger, row}
  end

  defp route do
    %Route{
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
          adapter_opts: [response_object: response("e1")]
        )
    }
  end

  defp response(refs),
    do: %{
      "summary" => %{"text" => "A source change was observed.", "evidence_refs" => refs},
      "hypotheses" => [],
      "questions" => []
    }

  test "commit history identity does not make unrelated files comparable" do
    ledger = Ledger.new() |> Ledger.enroll("work")

    {ledger, retry} =
      append(ledger, commit(@first, nil, "retry_policy.ex", "+def retry_limit, do: 3\n"), @now)

    {ledger, cache} =
      append(
        ledger,
        commit(
          @second,
          @first,
          "cache_policy.ex",
          "+Resource: retry_policy.ex\n+def cache_lifetime, do: 90\n"
        ),
        @now + 1
      )

    assert Knowledge.work_context(cache, ledger)["evidence"] == [cache]

    {ledger, edit} =
      append(
        ledger,
        sample(
          "retry",
          "retry_policy.ex",
          "-def retry_limit, do: 3\n+def retry_limit, do: 5\n",
          "git_diff"
        ),
        @now + 2
      )

    context = Knowledge.work_context(edit, ledger)
    assert context["evidence"] == [edit, retry]
    assert Knowledge.checkout_context_related?(context)

    assert %{
             "evidence" => [
               %{"role" => "anchor", "ref" => "e1"},
               %{"role" => "supporting_observation", "ref" => "e2"}
             ]
           } = Interpretation.model_input(context)

    assert Interpretation.prompt(context) =~ "Only e1 establishes the anchor's changes"
    assert Ledger.valid?(ledger)
  end

  test "different paths on one immutable commit remain complementary pages" do
    ledger = Ledger.new() |> Ledger.enroll("work")
    {ledger, first} = append(ledger, page(@first, "one.ex", 0), @now)
    {ledger, second} = append(ledger, page(@first, "two.ex", 1), @now + 1)
    context = Knowledge.work_context(second, ledger)
    assert context["evidence"] == [second, first]
    assert Knowledge.checkout_context_related?(context)

    assert get_in(Interpretation.model_input(context), [
             "evidence",
             Access.at(1),
             "data",
             "same_commit_as_anchor"
           ])
  end

  test "legacy mixed context is preserved but receives only one relevant replacement" do
    ledger = Ledger.new() |> Ledger.enroll("work")

    {ledger, retry} =
      append(ledger, commit(@first, nil, "retry_policy.ex", "+def retry_limit, do: 3\n"), @now)

    {ledger, cache} =
      append(
        ledger,
        commit(@second, @first, "cache_policy.ex", "+def cache_lifetime, do: 90\n"),
        @now + 1
      )

    current = Knowledge.work_context(cache, ledger)
    body = current |> Map.delete("id") |> Map.put("evidence", [cache, retry])
    legacy = Map.put(body, "id", Contract.digest(body))
    refute Knowledge.checkout_context_related?(legacy)
    assert {:ok, running} = Knowledge.start(ledger, legacy, route(), @now + 2)
    assert is_nil(Knowledge.checkout_candidate(running, cache, route(), @now + 2))
    assert {:ok, result} = Interpretation.reconcile(legacy, response("e1,e2"))
    old = Knowledge.settle(running, legacy["id"], "accepted", result, @now + 3)
    assert Ledger.valid?(old)
    assert Knowledge.checkout_candidate(old, cache, route(), @now + 4) == current
    assert {:ok, running} = Knowledge.start(old, current, route(), @now + 4)
    assert {:ok, result} = Interpretation.reconcile(current, response("e1"))
    new = Knowledge.settle(running, current["id"], "accepted", result, @now + 5)
    assert new["world_knowledge"][legacy["id"]] == old["world_knowledge"][legacy["id"]]
    assert Ledger.valid?(new)
    assert is_nil(Knowledge.checkout_candidate(new, cache, route(), @now + 100_000))
  end
end
