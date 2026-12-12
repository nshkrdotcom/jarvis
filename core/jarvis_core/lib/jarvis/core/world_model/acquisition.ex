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

  @plan_limit 128

  def normalize(ledger), do: Map.put_new(ledger, "acquisition_plans", %{})

  def valid?(ledger) do
    plans = ledger["acquisition_plans"]

    is_map(plans) and not is_struct(plans) and map_size(plans) <= @plan_limit and
      Enum.all?(plans, fn {id, row} ->
        Contract.keys?(row, ~w(id project_id question_ref arguments created_at_ms)) and
          id == row["id"] and Contract.utc_ms?(row["created_at_ms"]) and current?(ledger, row)
      end)
  end

  defp plan_id(ref, args), do: Contract.digest({:question_read_plan, ref, args})

  defp current?(ledger, row) do
    ref = row["question_ref"]
    args = row["arguments"]
    project = row["project_id"]

    Contract.keys?(ref, ~w(id revision kind identity)) and
      Contract.keys?(args, ~w(project_id resource_id revision)) and
      args["project_id"] == project and row["id"] == plan_id(ref, args) and
      check(ledger, project, ref) == :ok and Resources.check_read(ledger, args) == :ok
  end

  @doc "Save a trusted host's proposed target, not an approval or a job."
  def plan(ledger, project, question, revision, resource, resource_revision, now) do
    with {:ok, ref} <- bind(ledger, project, question, revision),
         {:ok, args} <- Resources.arguments(ledger, project, resource),
         true <- args["revision"] === resource_revision || {:error, :stale_resource_revision} do
      id = plan_id(ref, args)

      cond do
        existing = ledger["acquisition_plans"][id] ->
          {:ok, ledger, existing}

        map_size(ledger["acquisition_plans"]) >= @plan_limit ->
          {:error, :acquisition_plan_limit}

        true ->
          row = %{
            "id" => id,
            "project_id" => project,
            "question_ref" => ref,
            "arguments" => args,
            "created_at_ms" => now
          }

          {:ok, put_in(ledger, ["acquisition_plans", id], row), row}
      end
    end
  end

  def fetch_plan(ledger, project, id) do
    case ledger["acquisition_plans"][id] do
      %{"project_id" => ^project} = row ->
        if current?(ledger, row), do: {:ok, row}, else: {:error, :acquisition_plan_changed}

      _ ->
        {:error, :unknown_acquisition_plan}
    end
  end

  def discard_plan(ledger, project, id) do
    with {:ok, _} <- fetch_plan(ledger, project, id),
         do: {:ok, update_in(ledger, ["acquisition_plans"], &Map.delete(&1, id))}
  end

  def prune(ledger) do
    update_in(ledger, ["acquisition_plans"], fn rows ->
      Map.filter(rows, fn {_, row} -> current?(ledger, row) end)
    end)
  end

  def clear(ledger, project) do
    update_in(ledger, ["acquisition_plans"], fn rows ->
      Map.reject(rows, fn {_, row} -> row["project_id"] == project end)
    end)
  end

  def rows(ledger, project, limit) do
    ledger["acquisition_plans"]
    |> Map.values()
    |> Enum.filter(&(&1["project_id"] == project))
    |> Enum.sort_by(&{&1["created_at_ms"], &1["id"]}, :desc)
    |> Enum.take(limit)
  end

  def suggestions(rows) do
    Enum.map(rows, fn row ->
      %{
        "capability" => "resource.read",
        "version" => 1,
        "reason" => "planned_question_acquisition",
        "plan_id" => row["id"],
        "question_id" => row["question_ref"]["id"],
        "question_revision" => row["question_ref"]["revision"],
        "resource_id" => row["arguments"]["resource_id"],
        "revision" => row["arguments"]["revision"],
        "requires_review" => true
      }
    end)
  end

  @doc "Suggest at most eight missing excerpts from retained explicit task/resource associations."
  def recommend(ledger, project, questions) do
    planned =
      ledger["acquisition_plans"]
      |> Map.values()
      |> MapSet.new(&{&1["question_ref"]["id"], &1["arguments"]["resource_id"]})

    focus =
      ledger["resource_history"]
      |> Enum.filter(&(&1["project_id"] == project and &1["kind"] == "resource_focus"))
      |> Enum.sort_by(&{&1["observed_at_ms"], &1["id"]}, :desc)
      |> Enum.group_by(&get_in(&1, ["data", "task_context", "task", "id"]))

    candidates =
      for question <- questions,
          question["kind"] == "user_question" and question["status"] == "open",
          task when is_binary(task) <- [question["task_id"]],
          row <- Enum.uniq_by(Map.get(focus, task, []), & &1["record_id"]),
          not MapSet.member?(planned, {question["question_id"], row["record_id"]}),
          {:ok, args} <- [Resources.arguments(ledger, project, row["record_id"])],
          do: {question, row, args}

    candidates = Enum.take(candidates, 8)

    Enum.map_reduce(candidates, [], fn {question, row, args}, evidence ->
      [metadata | _] = Resources.evidence(ledger["resources"][args["resource_id"]])

      suggestion = %{
        "capability" => "resource.read",
        "version" => 1,
        "reason" => "historical_task_resource_association",
        "question_id" => question["question_id"],
        "question_revision" => question["revision"],
        "resource_id" => args["resource_id"],
        "revision" => args["revision"],
        "evidence_ids" => [row["id"], metadata["id"]],
        "requires_review" => true
      }

      {suggestion, [row, metadata | evidence]}
    end)
  end

  @doc false
  def forget_user_question(ledger, project, id) do
    question = user_id(project, id)

    update_in(ledger, ["jobs"], fn jobs ->
      retire_question_jobs(jobs, project, question)
    end)
  end

  @doc "Attach at most two currently retained reviewed excerpts per displayed question."
  def decorate(ledger, project, questions, task_id \\ nil) do
    if Enum.any?(questions, &(&1["kind"] in ~w(user_question model_question))),
      do: decorate_questions(ledger, project, questions, task_id),
      else: {questions, []}
  end

  defp decorate_questions(ledger, project, questions, task_id) do
    candidates =
      for row <- Resources.rows(ledger, project),
          evidence = row["excerpt"],
          not is_nil(evidence),
          is_nil(task_id) or get_in(evidence, ~w(data task_context task id)) == task_id,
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
              question_attempt(last)
            )
          else
            question
          end

        {question, Enum.map(matches, &elem(&1, 1)) ++ acc}
      end)

    {questions, Enum.uniq_by(evidence, & &1["id"])}
  end

  defp retire_question_jobs(jobs, project, question) do
    Map.new(jobs, fn {key, job} ->
      if job["project_id"] == project and get_in(job, ["question_ref", "id"]) == question,
        do: {key, Map.delete(job, "question_ref")},
        else: {key, job}
    end)
  end

  defp question_attempt(last) do
    if(last, do: Map.take(last, ~w(id status resource_ref question_ref)), else: nil)
  end
end
