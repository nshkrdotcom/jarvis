defmodule Jarvis.Cognition.HindsightTest do
  use ExUnit.Case, async: true
  alias Jarvis.Cognition.Hindsight

  @bank "g-" <> String.duplicate("a", 32)
  @root "/v1/default/banks/" <> @bank
  @first "d-" <> String.duplicate("1", 32)
  @second "d-" <> String.duplicate("2", 32)
  @op "170ef3e6-1b32-474f-8c3c-05db844e9128"
  @digest Base.encode16(:crypto.hash(:sha256, "timeout=3"), case: :lower)
  @job %{
    action: :retain,
    generation: @bank,
    operation: @op,
    document: @first,
    content: "timeout=3",
    digest: @digest
  }
  @facts %{
    "a" => %{"id" => "a", "text" => "first", "type" => "world", "document_id" => @first},
    "b" => %{"id" => "b", "text" => "second", "type" => "experience", "document_id" => @second}
  }
  @observation %{
    "id" => "o",
    "text" => "remote wording",
    "type" => "observation",
    "source_fact_ids" => ["a", "b"]
  }

  defp response(body), do: {:ok, 200, JSON.encode!(body)}

  defp recall(body) do
    request = fn :post, @root <> "/memories/recall", %{"include" => %{"source_facts" => _}} ->
      response(body)
    end

    Hindsight.recall(request, @bank, "delay")
  end

  test "an observation resolves both documents through the shared fact map in source order" do
    assert {:ok, [[@first, @second], [@second]], :available} =
             recall(%{"results" => [@observation, @facts["b"]], "source_facts" => @facts})
  end

  test "missing or mismatched support drops the entire observation and preserves direct facts" do
    for facts <- [
          nil,
          Map.delete(@facts, "b"),
          Map.put(@facts, "b", @facts["a"]),
          put_in(@facts, ["b", "document_id"], nil)
        ] do
      assert {:ok, [[@first]], :partial} =
               recall(%{
                 "results" => [Map.put(@observation, "document_id", @second), @facts["a"]],
                 "source_facts" => facts
               })
    end

    assert {:ok, [], :partial} =
             recall(%{"results" => [Map.delete(@observation, "source_fact_ids")]})

    assert {:ok, [[@first]], :partial} =
             recall(%{"results" => [@facts["a"]], "source_facts_truncated" => true})
  end

  test "a missing operation can be submitted once and confirmed by document read-back" do
    steps = start_supervised!({Agent, fn -> ["not_found", "completed"] end})

    request = fn
      :put, @root, _ ->
        response(%{bank_id: @bank})

      :get, @root <> "/operations/" <> @op, nil ->
        status = Agent.get_and_update(steps, fn [s | rest] -> {s, rest} end)
        response(%{operation_id: @op, status: status, child_operations: nil})

      :post,
      @root <> "/memories",
      %{
        "async" => true,
        "operation_id" => @op,
        "items" => [%{"document_id" => @first, "metadata" => %{"digest" => @digest}}]
      } ->
        response(%{success: true, items_count: 1, bank_id: @bank, operation_id: @op})

      :get, @root <> "/documents/" <> @first, nil ->
        response(%{
          bank_id: @bank,
          id: @first,
          original_text: "timeout=3",
          document_metadata: %{digest: @digest, manifest_version: "1"}
        })
    end

    assert :verified = Hindsight.perform(request, @job)
    assert [] = Agent.get(steps, & &1)
  end

  test "one-item retain waits for its only child and rejects other operation shapes" do
    child = %{
      operation_id: Ecto.UUID.generate(),
      items_count: 1,
      sub_batch_index: 1,
      status: "completed"
    }

    for {children, expected} <- [
          {[child], :verified},
          {[%{child | status: "processing"}], :pending},
          {[%{child | status: "failed"}], :conflict},
          {[child, child], :conflict},
          {[%{child | operation_id: @op}], :conflict}
        ] do
      request = fn
        :put, @root, _ ->
          response(%{bank_id: @bank})

        :get, @root <> "/operations/" <> @op, nil ->
          response(%{operation_id: @op, status: "completed", child_operations: children})

        :get, @root <> "/documents/" <> @first, nil ->
          response(%{bank_id: @bank, id: @first, original_text: "timeout=3"})
      end

      assert ^expected = Hindsight.perform(request, @job)
    end
  end

  test "a partial or ambiguous bank listing never confirms deletion" do
    for {body, expected} <- [
          {%{banks: [], total: 0, offset: 0, limit: 100}, :deleted},
          {%{banks: [%{bank_id: @bank}], total: 1, offset: 0, limit: 100}, :unknown},
          {%{banks: [], total: 1, offset: 0, limit: 100}, :unknown},
          {[], :unknown}
        ] do
      request = fn
        :delete, @root, nil -> response(%{success: true})
        :get, "/v1/default/banks" <> _, nil -> response(body)
      end

      assert ^expected = Hindsight.perform(request, %{action: :retire, generation: @bank})
    end
  end

  @episodes [
    "On Monday, the Atlas billing export stopped because the staging disk was full.",
    "On Tuesday, the Atlas billing export resumed after the team moved temporary files to a larger volume."
  ]
  @question "Why did invoice delivery stall? Which remedy worked?"

  @tag :live
  @tag :slow
  @tag timeout: 480_000
  @tag reason:
         "Only local Hindsight with Ollama can establish cross-document recall, read-back and confirmed deletion. Run through the locked uv environment."
  test "a paraphrase with no matching terms returns both episodes from the pinned local service" do
    unless System.get_env("TRIAL_SPEC") && System.get_env("HINDSIGHT_API_TENANT_API_KEY") do
      flunk("From the Jarvis root run uv run --locked --script scripts/qualify_hindsight.py")
    end

    terms = Jarvis.Core.EvidencePassage.terms(@question)

    refute Enum.any?(@episodes, &Jarvis.Core.EvidencePassage.matching(&1, terms, 2048))

    IO.puts("No literal match in either original")
    {:ok, _} = Application.ensure_all_started(:req)
    key = System.fetch_env!("HINDSIGHT_API_TENANT_API_KEY")
    config = %{openapi: System.fetch_env!("TRIAL_SPEC"), permit: fn -> true end}
    bank = id("g-")
    invoke = fn job -> Hindsight.execute(key, config, Map.put(job, :generation, bank)) end

    try do
      documents = Enum.map(@episodes, &retain(invoke, &1))
      IO.puts("Both documents verified")
      await_consolidation(key, bank, now() + 90_000)
      result = recall_result(invoke, documents)
      IO.puts("Paraphrase result #{result}")

      assert result in [:both_documents, :joint_attribution]
    after
      case invoke.(%{action: :retire}) do
        :deleted -> IO.puts("Bank deletion confirmed")
        outcome -> raise "Deletion unconfirmed (#{outcome})"
      end
    end
  end

  defp id(prefix), do: prefix <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
  defp now, do: System.monotonic_time(:millisecond)

  defp retain(invoke, content) do
    job = %{
      action: :retain,
      document: id("d-"),
      operation: Ecto.UUID.generate(),
      content: content,
      digest: Base.encode16(:crypto.hash(:sha256, content), case: :lower)
    }

    poll(invoke, job, now() + 170_000)
  end

  defp poll(invoke, job, deadline) do
    case invoke.(job) do
      :verified ->
        job.document

      result when result in [:pending, :unknown] ->
        if now() >= deadline, do: raise("retain deadline exceeded (#{result})")
        Process.sleep(1_000)
        poll(invoke, job, deadline)

      result ->
        raise "retain failed (#{result})"
    end
  end

  # A retain acknowledgement covers ingestion. The real service consolidates
  # asynchronously. Wait for its own completion signal before testing recall.
  defp await_consolidation(key, bank, deadline) do
    response =
      Req.get("http://127.0.0.1:8888/v1/default/banks/" <> bank <> "/stats",
        headers: [{"authorization", "Bearer " <> key}],
        retry: false,
        redirect: false,
        receive_timeout: 5_000
      )

    case response do
      {:ok,
       %{
         status: 200,
         body: %{
           "bank_id" => ^bank,
           "total_documents" => 2,
           "failed_operations" => 0,
           "failed_consolidation" => 0,
           "pending_operations" => 0,
           "pending_consolidation" => 0,
           "total_observations" => count
         }
       }} ->
        IO.puts("Bank settled with #{count} observations")

      {:ok,
       %{
         status: 200,
         body: %{
           "bank_id" => ^bank,
           "failed_operations" => 0,
           "failed_consolidation" => 0,
           "pending_operations" => ops,
           "pending_consolidation" => pending
         }
       }}
      when ops > 0 or pending > 0 ->
        if now() >= deadline, do: flunk("consolidation deadline exceeded")
        Process.sleep(1_000)
        await_consolidation(key, bank, deadline)

      {:ok, %{status: status}} ->
        flunk("bank failed or returned inconsistent counters (HTTP #{status})")

      _ ->
        flunk("bank status unavailable")
    end
  end

  defp recall_result(invoke, documents) do
    case invoke.(%{action: :recall, question: @question}) do
      {:ok, groups, coverage} ->
        IO.puts("Recall coverage #{coverage}, #{length(groups)} attributed results")

        cond do
          Enum.any?(groups, &(documents -- &1 == [])) -> :joint_attribution
          documents -- List.flatten(groups) == [] -> :both_documents
          true -> :incomplete
        end

      {:error, reason} ->
        flunk("recall failed (#{reason})")

      _ ->
        flunk("recall service unavailable")
    end
  end
end
