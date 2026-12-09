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

  test "successive checkout diffs require two separately grounded observation accounts" do
    ledger = Ledger.new() |> Ledger.enroll("work")

    {ledger, base} =
      append(ledger, commit(@first, nil, "retry_policy.ex", "+def retry_limit, do: 3\n"), @now)

    {ledger, earlier} =
      append(
        ledger,
        sample(
          "retry",
          "retry_policy.ex",
          "-def retry_limit, do: 3\n+def retry_limit, do: 5\n",
          "git_diff"
        ),
        @now + 1
      )

    prior_context = Knowledge.work_context(earlier, ledger)
    refute Interpretation.working_comparison?(prior_context)
    refute "previous_observation" in Interpretation.schema(prior_context)["required"]

    prior_response =
      put_in(response("e1,e2"), ["summary", "text"], "Retry limit changed from 3 to 5.")

    assert {:ok, running} = Knowledge.start(ledger, prior_context, route(), @now + 2)
    assert {:ok, prior_result} = Interpretation.reconcile(prior_context, prior_response)
    ledger = Knowledge.settle(running, prior_context["id"], "accepted", prior_result, @now + 3)

    {ledger, latest} =
      append(
        ledger,
        sample(
          "retry",
          "retry_policy.ex",
          "-def retry_limit, do: 3\n+def retry_limit, do: 7\n",
          "git_diff"
        ),
        @now + 4
      )

    # The absence of a known commit must not make two missing commit IDs match.
    assert is_nil(ledger["checkout_frontiers"]["work"])
    assert Knowledge.checkout_attention_priority(ledger, latest) == 0
    assert Knowledge.checkout_attention_priority(ledger, earlier) == 3
    assert Knowledge.checkout_attention_priority(ledger, base) == 3
    with_frontier = put_in(ledger, ["checkout_frontiers", "work"], @first)
    assert Knowledge.checkout_attention_priority(with_frontier, latest) == 0
    assert Knowledge.checkout_attention_priority(with_frontier, earlier) == 3
    assert Knowledge.checkout_attention_priority(with_frontier, base) == 1

    context = Knowledge.work_context(latest, ledger)
    assert context["evidence"] == [latest, earlier, base]
    assert Interpretation.working_comparison?(context)
    assert is_map(context["prior_interpretation"])
    input = Interpretation.model_input(context)
    refute Map.has_key?(input, "prior_interpretation")
    assert [first, second, third] = input["evidence"]
    assert first["role"] == "anchor"
    assert second["role"] == "previous_working_observation"
    assert third["role"] == "supporting_observation"

    assert Enum.map(input["evidence"], & &1["data"]["text"]) ==
             Enum.map(context["evidence"], & &1["data"]["text"])

    assert "previous_observation" in Interpretation.schema(context)["required"]

    assert get_in(
             Interpretation.schema(context),
             ~w(properties previous_observation properties evidence_refs enum)
           ) == ["e2"]

    assert Interpretation.prompt(context) =~ "earlier observed AFTER-state"
    assert Interpretation.prompt(context) =~ "NOT to the other working observation"

    # Correct citations alone must not satisfy the new comparison contract.
    omitted =
      put_in(response("e1,e2,e3"), ["summary", "text"], "Retry limit changed from 3 to 7.")

    assert {:error, :invalid_interpretation_comparison} =
             Interpretation.reconcile(context, omitted)

    assert %{
             group_allowed: true,
             missing_ref_mask: 0,
             comparison_required: true,
             comparison_present: false,
             comparison_valid: false,
             comparison_check: :missing_comparison_fields
           } =
             Interpretation.citation_metadata(context, omitted, nil)

    candidate =
      Map.put(omitted, "previous_observation", %{
        "text" => "Retry limit was 5.",
        "evidence_refs" => "e2"
      })

    for {bad, check} <- [
          {put_in(candidate, ["previous_observation", "evidence_refs"], "e3"),
           :invalid_previous_observation_reference},
          {put_in(candidate, ["previous_observation", "text"], "   "),
           :invalid_previous_observation_text},
          {put_in(candidate, ["summary", "text"], String.duplicate("x", 226)),
           :invalid_current_observation_text},
          {Map.put(candidate, "previous_observation", []), :invalid_comparison_shape}
        ] do
      assert {:error, :invalid_interpretation_comparison} = Interpretation.reconcile(context, bad)

      assert %{comparison_valid: false, comparison_check: ^check} =
               Interpretation.citation_metadata(context, bad, nil)
    end

    reason = "invalid_interpretation_comparison"
    assert Interpretation.model_input(context, reason) == input

    assert get_in(
             Interpretation.schema(context, reason),
             ~w(properties summary properties evidence_refs enum)
           ) == ["e1,e2,e3"]

    assert Interpretation.prompt(context, reason) =~ "separate working-observation contract"

    assert {:error, :invalid_interpretation_anchor} =
             Interpretation.reconcile(
               context,
               put_in(candidate, ["summary", "evidence_refs"], "e1,e2"),
               reason
             )

    assert {:ok, result} = Interpretation.reconcile(context, candidate, reason)

    assert result["summary"]["text"] ==
             "Current working observation: Retry limit changed from 3 to 7. Earlier working observation: Retry limit was 5."

    assert result["summary"]["evidence_ids"] == [latest["id"], earlier["id"], base["id"]]
    refute Map.has_key?(result, "previous_observation")
    assert {:ok, ^result} = Interpretation.validate_result(context, result)

    comparison_route = %{
      route()
      | client:
          Inference.Client.new!(
            adapter: Inference.Adapters.Mock,
            model: "fixture",
            adapter_opts: [response_object: candidate]
          )
    }

    assert Jarvis.Cognition.interpret(comparison_route, context, reason) == {:ok, result}

    assert %{
             comparison_required: true,
             comparison_present: true,
             comparison_valid: true,
             comparison_check: :ok
           } =
             Interpretation.citation_metadata(context, candidate, reason)

    # The wire-only addition must not invalidate old stored results or change
    # the context identity and retry limit.
    old_result = put_in(result, ["summary", "text"], "Retry limit changed from 3 to 7.")
    assert {:ok, ^old_result} = Interpretation.validate_result(context, old_result)
    id = context["id"]
    assert {:ok, running} = Knowledge.start(ledger, context, route(), @now + 5)
    failed = Knowledge.settle(running, id, "failed", :invalid_interpretation_comparison, @now + 6)
    assert Knowledge.checkout_retry_pending?(failed["world_knowledge"][id])
    assert is_nil(Knowledge.checkout_candidate(failed, latest, route(), @now + 10_005))
    assert Knowledge.checkout_candidate(failed, latest, route(), @now + 10_006) == context
    assert {:ok, retry} = Knowledge.start(failed, context, route(), @now + 10_006)
    assert retry["world_knowledge"][id]["attempts"] == 2

    terminal =
      Knowledge.settle(retry, id, "failed", :invalid_interpretation_comparison, @now + 10_007)

    refute Knowledge.checkout_retry_pending?(terminal["world_knowledge"][id])
    assert is_nil(Knowledge.checkout_candidate(terminal, latest, route(), @now + 100_000))
    assert Ledger.valid?(terminal)
    accepted = Knowledge.settle(retry, id, "accepted", result, @now + 10_007)
    assert Ledger.valid?(accepted)
    assert is_nil(Knowledge.checkout_candidate(accepted, latest, route(), @now + 100_000))
  end

  test "committed page recovery preserves failed context and reports exact durable status" do
    ledger = Ledger.new() |> Ledger.enroll("work")
    {ledger, first} = append(ledger, page(@first, "one.ex", 0), @now)
    {ledger, second} = append(ledger, page(@first, "two.ex", 1), @now + 1)
    ledger = put_in(ledger, ["checkout_frontiers", "work"], @first)
    context = Knowledge.work_context(second, ledger)
    id = context["id"]
    assert context["evidence"] == [second, first]

    assert %{"page_states" => [_, %{"status" => "ready", "attempts" => []}]} =
             Knowledge.checkout_coverage(ledger, "work", "checkout", route(), @now + 1)

    assert {:ok, running} = Knowledge.start(ledger, context, route(), @now + 2)
    failed = Knowledge.settle(running, id, "failed", :invalid_interpretation_anchor, @now + 3)

    assert %{
             "page_states" => [
               _,
               %{
                 "status" => "retry_wait",
                 "retry_due_at_ms" => due,
                 "attempts" => [
                   %{
                     "context" => ^id,
                     "attempts" => 1,
                     "reason" => "invalid_interpretation_anchor"
                   }
                 ]
               }
             ]
           } =
             Knowledge.checkout_coverage(failed, "work", "checkout", route(), @now + 4)

    assert due == @now + 10_003
    assert Knowledge.checkout_candidate(failed, second, route(), due) == context
    assert {:ok, retry} = Knowledge.start(failed, context, route(), due)
    exhausted = Knowledge.settle(retry, id, "failed", :invalid_interpretation_anchor, due + 1)
    fallback = Knowledge.checkout_candidate(exhausted, second, route(), due + 2)
    fallback_id = fallback["id"]
    assert fallback_id != id
    assert fallback["evidence"] == [second]
    refute Map.has_key?(fallback, "prior_interpretation")

    assert %{"page_states" => [_, %{"status" => "recovery_ready", "candidate" => ^fallback_id}]} =
             Knowledge.checkout_coverage(exhausted, "work", "checkout", route(), due + 2)

    assert {:ok, recovering} = Knowledge.start(exhausted, fallback, route(), due + 2)
    assert is_nil(Knowledge.checkout_candidate(recovering, second, route(), due + 3))
    assert {:ok, result} = Interpretation.reconcile(fallback, response("e1"))
    accepted = Knowledge.settle(recovering, fallback_id, "accepted", result, due + 3)
    assert accepted["world_knowledge"][id] == exhausted["world_knowledge"][id]
    assert Ledger.valid?(accepted)
    assert is_nil(Knowledge.checkout_candidate(accepted, second, route(), due + 100_000))

    assert %{
             "accepted_pages" => 1,
             "page_states" => [_, %{"status" => "accepted", "recovered" => true}]
           } =
             Knowledge.checkout_coverage(accepted, "work", "checkout", route(), due + 4)

    recovery_failed =
      Knowledge.settle(recovering, fallback_id, "failed", :invalid_interpretation_shape, due + 3)

    assert Knowledge.checkout_candidate(recovery_failed, second, route(), due + 10_003) ==
             fallback

    assert {:ok, retry} = Knowledge.start(recovery_failed, fallback, route(), due + 10_003)

    terminal =
      Knowledge.settle(retry, fallback_id, "failed", :invalid_interpretation_shape, due + 10_004)

    assert is_nil(Knowledge.checkout_candidate(terminal, second, route(), due + 100_000))

    assert %{
             "accepted_pages" => 0,
             "page_states" => [_, %{"status" => "terminal", "attempts" => attempts}]
           } =
             Knowledge.checkout_coverage(terminal, "work", "checkout", route(), due + 100_000)

    assert Enum.map(attempts, & &1["attempts"]) == [2, 2]
    assert Ledger.valid?(terminal)
    # A user correction blocks creating any further recovery identity.
    corrected = put_in(exhausted, ["intent", "corrections", id], %{})
    assert is_nil(Knowledge.checkout_candidate(corrected, second, route(), due + 2))
    # A non-validation provider failure does not authorize a simplified context.
    assert {:ok, provider_retry} = Knowledge.start(failed, context, route(), due)
    provider_failed = Knowledge.settle(provider_retry, id, "failed", :inference_failed, due + 1)
    assert is_nil(Knowledge.checkout_candidate(provider_failed, second, route(), due + 100_000))
    assert Knowledge.checkout_attention_priority(ledger, first) == 1

    assert Knowledge.checkout_attention_priority(
             put_in(ledger, ["checkout_frontiers", "work"], @second),
             first
           ) == 3
  end

  test "checkout attention prefers the pending commit over the completed frontier" do
    ledger = Ledger.new() |> Ledger.enroll("work")
    {ledger, first} = append(ledger, commit(@first, nil, "base.ex", "+value 3\n"), @now)
    ledger = put_in(ledger, ["checkout_frontiers", "work"], @first)
    assert Knowledge.checkout_attention_priority(ledger, first) == 1

    sample = Map.put(page(@second, "one.ex", 0), "parent", @first)

    assert {:ok, pending} =
             Knowledge.record_commit(ledger, "work", sample, "checkout", @first, @now + 1)

    [current, ^first] = pending["work_samples"]
    assert pending["checkout_frontiers"]["work"] == @first
    assert pending["checkout_progress"]["work"]["commit"] == @second
    assert Knowledge.checkout_attention_priority(pending, current) == 1
    assert Knowledge.checkout_attention_priority(pending, first) == 3
    assert Ledger.valid?(pending)

    final_page = Map.put(page(@second, "two.ex", 1), "parent", @first)

    assert {:ok, settled} =
             Knowledge.record_commit(pending, "work", final_page, "checkout", @first, @now + 2)

    [last, ^current, ^first] = settled["work_samples"]
    assert settled["checkout_frontiers"]["work"] == @second
    assert is_nil(settled["checkout_progress"]["work"])
    assert Knowledge.checkout_attention_priority(settled, last) == 1
    assert Knowledge.checkout_attention_priority(settled, current) == 1
    assert Knowledge.checkout_attention_priority(settled, first) == 3
    assert Ledger.valid?(settled)
  end

  test "new checkout interpretation refuses capacity rather than evicting earlier attempts" do
    ledger = Ledger.new() |> Ledger.enroll("work")
    capacity = Knowledge.interpretation_capacity()

    ledger =
      Enum.reduce(1..capacity, ledger, fn i, acc ->
        revision = Base.encode16(:crypto.hash(:sha, Integer.to_string(i)), case: :lower)
        {acc, row} = append(acc, commit(revision, nil, "file_#{i}.ex", "+value #{i}\n"), @now + i)
        context = Knowledge.work_context(row, acc)
        assert {:ok, running} = Knowledge.start(acc, context, route(), @now + i)
        Knowledge.settle(running, context["id"], "failed", :context_limit, @now + i)
      end)

    [latest, previous | _] = ledger["work_samples"]
    context = Knowledge.work_context(latest, ledger)
    body = context |> Map.delete("id") |> Map.put("evidence", [latest, previous])
    extra = Map.put(body, "id", Contract.digest(body))

    assert {:error, :checkout_interpretation_full} =
             Knowledge.start(ledger, extra, route(), @now + 300)

    assert map_size(ledger["world_knowledge"]) == capacity
    # An unrelated rolling scan cannot evict a protected checkout attempt.
    scanned =
      Knowledge.record_scan(
        ledger,
        "work",
        Map.put(@facts, "scanned_at_ms", @now + capacity),
        nil
      )

    scan = Knowledge.scan_context(hd(scanned["scan_history"]), scanned["scan_history"])

    assert {:error, :checkout_interpretation_full} =
             Knowledge.start(scanned, scan, route(), @now + capacity)

    assert Ledger.valid?(ledger)
  end
end
