defmodule Jarvis.Core.WorldModel.TaskQuestions do
  @moduledoc "Read-only task-scoped question and reviewed acquisition status with retained support."
  alias Jarvis.Core.WorldModel.{Acquisition, Evidence, Intent, Knowledge, Resources}

  @limit 3
  @target_limit 2

  @doc false
  def selected(ledger, project) do
    case Intent.context(ledger, project) do
      %{"task" => %{"id" => id}} ->
        {:ok, packet} = project(ledger, project, id)
        packet

      nil ->
        nil
    end
  end

  @doc "Project a task's retained questions independently of the ordinary world-model page."
  def project(ledger, project, id) do
    case ledger["intent"]["tasks"][id] do
      %{"project_id" => ^project} = task -> {:ok, build(ledger, project, task)}
      _ -> {:error, :unknown_task}
    end
  end

  defp build(ledger, project, task) do
    task_id = task["id"]

    candidates =
      user_questions(ledger, project, task_id) ++ model_questions(ledger, project, task_id)

    selected =
      candidates
      |> Enum.sort_by(fn {q, _, _, _} ->
        {priority(q["status"]), priority_kind(q["kind"]), -q["updated_at_ms"], q["question_id"]}
      end)
      |> Enum.take(@limit)

    {decorated, acquired} =
      Acquisition.decorate(ledger, project, Enum.map(selected, &elem(&1, 0)), task_id)

    acquired = Map.new(acquired, &{&1["id"], &1})
    plans = Acquisition.rows(ledger, project, 128)

    {questions, support} =
      Enum.zip(selected, decorated)
      |> Enum.map_reduce([], fn {{_, basis, revisions, original}, question}, acc ->
        {view, rows} =
          detail(ledger, project, task, question, {basis, revisions, original}, acquired, plans)

        {view, rows ++ acc}
      end)

    evidence = Enum.uniq_by(support, & &1["id"])

    %{
      "project_id" => project,
      "task_id" => task_id,
      "task_revision" => task["revision"],
      "basis" => "explicit_task_links_and_retained_citations",
      "questions" => questions,
      "retained_counts" => %{
        "open" => count(candidates, "open"),
        "deferred" => count(candidates, "deferred"),
        "resolved" => count(candidates, "resolved")
      },
      "truncated" => length(candidates) > @limit,
      "evidence_ids" => Enum.map(evidence, & &1["id"]),
      "evidence" => evidence
    }
  end

  defp priority("open"), do: 0
  defp priority("deferred"), do: 1
  defp priority("resolved"), do: 2
  defp priority_kind("user_question"), do: 0
  defp priority_kind("model_question"), do: 1
  defp count(rows, status), do: Enum.count(rows, fn {q, _, _, _} -> q["status"] == status end)

  defp user_questions(ledger, project, task) do
    for row <- Map.values(ledger["intent"]["questions"]),
        row["project_id"] == project and row["task_id"] == task do
      question =
        Map.merge(row, %{
          "kind" => "user_question",
          "question_id" => Acquisition.user_id(project, row["id"])
        })

      record = Evidence.new("user_question", project, row["id"], row["updated_at_ms"], row)
      {question, "explicit_user_task", [], [record]}
    end
  end

  # A model question is task-associated only if every original citation has
  # the same explicit frozen task. A mixed/uncited scope is not guessed.
  defp model_questions(ledger, project, task) do
    ledger
    |> Knowledge.records(project, 256)
    |> Enum.filter(fn row ->
      row["status"] == "accepted" and not Map.has_key?(ledger["intent"]["corrections"], row["id"])
    end)
    |> Enum.flat_map(fn row ->
      index = Map.new(row["context"]["evidence"], &{&1["id"], &1})
      answers = Knowledge.answer_evidence([row])

      for q <- Knowledge.summary_questions(row),
          refs = q["evidence_ids"],
          refs != [],
          cited = Enum.map(refs, &index[&1]),
          Enum.all?(cited, &(task_id(&1) == task)) do
        revisions = cited |> Enum.map(&task_revision/1) |> Enum.uniq() |> Enum.sort()
        resolution = Enum.filter(answers, &(&1["id"] in q["resolution_evidence_ids"]))
        {q, "all_original_citations_task_bound", revisions, cited ++ resolution}
      end
    end)
  end

  defp task_id(row), do: get_in(row || %{}, ~w(data task_context task id))
  defp task_revision(row), do: get_in(row, ~w(data task_context task revision))

  defp detail(ledger, project, task, q, {basis, revisions, original}, acquired, plans) do
    links =
      q["acquired_evidence"]
      |> Enum.filter(&(task_id(acquired[&1["evidence_id"]]) == task["id"]))
      |> Enum.map(fn link ->
        observed = task_revision(acquired[link["evidence_id"]])

        Map.merge(link, %{
          "question_revision_matches" => link["question_revision"] == q["revision"],
          "task_revision_at_acquisition" => observed,
          "task_revision_matches" => observed == task["revision"]
        })
      end)

    matching_plans =
      Enum.filter(plans, fn row ->
        row["question_ref"]["id"] == q["question_id"] and
          row["question_ref"]["revision"] == q["revision"]
      end)

    {drafts, draft_evidence} =
      matching_plans
      |> Enum.take(@target_limit)
      |> Enum.map_reduce([], fn row, acc ->
        args = row["arguments"]
        [metadata | _] = Resources.evidence(ledger["resources"][args["resource_id"]])

        draft = %{
          "plan_id" => row["id"],
          "resource_id" => args["resource_id"],
          "resource_revision" => args["revision"],
          "question_revision" => q["revision"],
          "metadata_evidence_id" => metadata["id"],
          "requires_review" => true
        }

        {draft, [metadata | acc]}
      end)

    {suggestions, suggested_support} = Acquisition.recommend(ledger, project, [q])
    suggestions = Enum.take(suggestions, @target_limit)
    suggestion_refs = Enum.flat_map(suggestions, & &1["evidence_ids"])
    suggested_support = Enum.filter(suggested_support, &(&1["id"] in suggestion_refs))

    {attempt, attempt_support} = last_attempt(ledger, project, q)

    view = %{
      "question_id" => q["question_id"],
      "kind" => q["kind"],
      "basis" => basis,
      "text" => q["text"],
      "status" => q["status"],
      "revision" => q["revision"],
      "resolution" => q["resolution"],
      "resolution_basis" => if(q["status"] == "resolved", do: "user_asserted", else: nil),
      "task_revisions_at_citation" => revisions,
      "original_task_revisions_match" =>
        if(revisions == [], do: nil, else: revisions == [task["revision"]]),
      "evidence_ids" => Enum.map(original, & &1["id"]),
      "resolution_evidence_ids" =>
        if(q["kind"] == "model_question",
          do: q["resolution_evidence_ids"],
          else: if(q["status"] == "resolved", do: Enum.map(original, & &1["id"]), else: [])
        ),
      "acquired_evidence" => links,
      "last_acquisition" => attempt,
      "read_drafts" => drafts,
      "read_drafts_truncated" => length(matching_plans) > @target_limit,
      "suggestions" => suggestions
    }

    {view,
     original ++
       Enum.map(links, &acquired[&1["evidence_id"]]) ++
       draft_evidence ++ suggested_support ++ attempt_support}
  end

  defp last_attempt(ledger, project, q) do
    with %{"resource_ref" => ref, "question_ref" => question_ref} = job <- q["last_acquisition"],
         %{"project_id" => ^project, "revision" => revision} = resource <-
           ledger["resources"][ref["resource_id"]] do
      [metadata | _] = Resources.evidence(resource)
      receipt = ledger["receipts"][job["id"]]

      receipt_record =
        if receipt do
          Evidence.new("operation_receipt", project, job["id"], receipt["at_ms"], %{
            "status" => receipt["status"],
            "type" => "resource.read"
          })
        end

      attempt = %{
        "basis" => "retained_job_status",
        "metadata_evidence_id" => metadata["id"],
        "receipt_evidence_id" => if(receipt_record, do: receipt_record["id"], else: nil),
        "operation_id" => job["id"],
        "status" => job["status"],
        "resource_id" => ref["resource_id"],
        "resource_revision" => ref["revision"],
        "resource_revision_matches" => ref["revision"] == revision,
        "question_revision" => question_ref["revision"],
        "question_revision_matches" => question_ref["revision"] == q["revision"]
      }

      {attempt, [metadata | List.wrap(receipt_record)]}
    else
      _ -> {nil, []}
    end
  end
end
