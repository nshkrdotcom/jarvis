defmodule Jarvis.Core.WorldModel.Acquisition do
  @moduledoc "Bind a host-chosen resource read to an exact unresolved question. Evidence is not an answer."
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.{Knowledge, Resources}

  def user_id(project, id), do: Contract.digest({:user_question, project, id})

  defp find(ledger, project, id) do
    user =
      Enum.find_value(ledger["intent"]["questions"], fn {key, row} ->
        if row["project_id"] == project and user_id(project, key) == id do
          Map.merge(row, %{"question_id" => id, "kind" => "user_question"})
        end
      end)

    user || Enum.find(Knowledge.questions(ledger, project, 768), &(&1["question_id"] == id))
  end

  defp identity(question) do
    Contract.digest(
      Map.take(
        question,
        ~w(question_id kind text task_id created_at_ms interpretation_id evidence_ids)
      )
    )
  end

  def bind(ledger, project, id, revision) do
    case find(ledger, project, id) do
      %{"status" => "open", "revision" => ^revision, "kind" => kind} = question ->
        {:ok,
         %{"id" => id, "revision" => revision, "kind" => kind, "identity" => identity(question)}}

      nil ->
        {:error, :unknown_acquisition_question}

      _ ->
        {:error, :question_changed}
    end
  end

  def check(_, _, nil), do: :ok

  def check(ledger, project, ref) do
    case bind(ledger, project, ref["id"], ref["revision"]) do
      {:ok, ^ref} -> :ok
      _ -> {:error, :question_changed}
    end
  end

  @doc false
  def forget_user_question(ledger, project, id) do
    question = user_id(project, id)

    update_in(ledger, ["jobs"], fn jobs ->
      Map.new(jobs, fn {key, job} ->
        if job["project_id"] == project and get_in(job, ["question_ref", "id"]) == question,
          do: {key, Map.delete(job, "question_ref")},
          else: {key, job}
      end)
    end)
  end

  @doc "Attach at most two currently retained reviewed excerpts per displayed question."
  def decorate(ledger, project, questions) do
    if Enum.any?(questions, &(&1["kind"] in ~w(user_question model_question))),
      do: decorate_questions(ledger, project, questions),
      else: {questions, []}
  end

  defp decorate_questions(ledger, project, questions) do
    candidates =
      for row <- Resources.rows(ledger, project),
          evidence = row["excerpt"],
          not is_nil(evidence),
          ref = get_in(ledger, ["jobs", evidence["data"]["operation_id"], "question_ref"]),
          not is_nil(ref),
          do: {ref, evidence}

    attempts =
      ledger["jobs"]
      |> Map.values()
      |> Enum.filter(&(&1["project_id"] == project and is_map(&1["question_ref"])))
      |> Enum.group_by(&get_in(&1, ["question_ref", "id"]))

    {questions, evidence} =
      Enum.map_reduce(questions, [], fn question, acc ->
        question_identity = identity(question)

        matches =
          candidates
          |> Enum.filter(fn {ref, _} ->
            ref["id"] == question["question_id"] and ref["kind"] == question["kind"] and
              ref["identity"] == question_identity
          end)
          |> Enum.sort_by(fn {_, e} -> {e["observed_at_ms"], e["id"]} end, :desc)
          |> Enum.take(2)

        links =
          Enum.map(matches, fn {ref, e} ->
            %{
              "evidence_id" => e["id"],
              "resource_id" => e["record_id"],
              "resource_revision" => e["data"]["revision"],
              "question_revision" => ref["revision"]
            }
          end)

        last =
          attempts
          |> Map.get(question["question_id"], [])
          |> Enum.filter(&(get_in(&1, ["question_ref", "identity"]) == question_identity))
          |> Enum.max_by(&{&1["created_at_ms"], &1["id"]}, fn -> nil end)

        question =
          if question["kind"] in ~w(user_question model_question) do
            question
            |> Map.put("acquired_evidence", links)
            |> Map.put(
              "last_acquisition",
              if(last, do: Map.take(last, ~w(id status resource_ref question_ref)), else: nil)
            )
          else
            question
          end

        {question, Enum.map(matches, &elem(&1, 1)) ++ acc}
      end)

    {questions, Enum.uniq_by(evidence, & &1["id"])}
  end
end
