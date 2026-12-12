defmodule Jarvis.Core.WorldModel.Planning do
  @moduledoc "Revision-controlled user task plans and evidence-linked progress, not automatic completion."
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.{Evidence, Knowledge}

  @limit 256
  @max_links 7
  @max_refs 4

  def normalize(ledger), do: Map.put_new(ledger, "task_plans", %{})

  def valid?(ledger) do
    plans = ledger["task_plans"]

    is_map(plans) and not is_struct(plans) and map_size(plans) <= @limit and
      valid_rows?(ledger, plans) and
      Enum.all?(plans, fn {id, row} -> acyclic?(plans, id, row["prerequisites"]) end)
  end

  defp valid_rows?(ledger, plans) do
    index = support_index(ledger, Map.values(plans))
    Enum.all?(plans, fn {id, row} -> valid_row?(ledger, id, row, index) end)
  end

  defp valid_row?(ledger, id, row, index) do
    Contract.keys?(row, ~w(task_id project_id revision updated_at_ms prerequisites progress)) and
      Contract.id?(id) and row["task_id"] == id and
      task?(ledger, row["project_id"], id) and Contract.sequence?(row["revision"]) and
      Contract.utc_ms?(row["updated_at_ms"]) and
      valid_links?(ledger, row["project_id"], id, row["prerequisites"]) and
      valid_progress?(row["progress"], Map.get(index, {row["project_id"], id}, []))
  end

  defp task?(ledger, project, id) do
    Contract.id?(project) and Contract.id?(id) and
      match?(%{"project_id" => ^project}, ledger["intent"]["tasks"][id])
  end

  defp valid_links?(ledger, project, id, links) do
    is_list(links) and length(links) <= @max_links and links == Enum.sort(Enum.uniq(links)) and
      Enum.all?(links, &(&1 != id and task?(ledger, project, &1)))
  end

  defp acyclic?(plans, id, links), do: not reaches?(plans, links, id, %{})

  defp reaches?(_, [], _, _), do: false

  defp reaches?(plans, [id | rest], target, seen) do
    cond do
      id == target ->
        true

      Map.has_key?(seen, id) ->
        reaches?(plans, rest, target, seen)

      true ->
        next = get_in(plans, [id, "prerequisites"]) || []
        reaches?(plans, next ++ rest, target, Map.put(seen, id, true))
    end
  end

  # Only independently retained, task-associated historical evidence is eligible.
  # A user note references it; it does not convert activity into proof of progress.
  defp support_index(ledger, rows) do
    if Enum.any?(rows, &(is_map(&1) and not is_nil(&1["progress"]))) do
      episodes =
        ledger["episodes"]
        |> Enum.filter(&(not is_nil(&1["task_context"])))
        |> Enum.map(&Knowledge.episode_evidence/1)

      excerpts = Enum.flat_map(Map.values(ledger["resources"]), &List.wrap(&1["excerpt"]))

      (episodes ++ ledger["resource_history"] ++ excerpts)
      |> Enum.filter(&(not is_nil(get_in(&1, ["data", "task_context", "task", "id"]))))
      |> Enum.uniq_by(& &1["id"])
      |> Enum.group_by(&{&1["project_id"], get_in(&1, ["data", "task_context", "task", "id"])})
    else
      %{}
    end
  end

  defp valid_progress?(nil, _), do: true

  defp valid_progress?(progress, evidence) do
    Contract.keys?(progress, ~w(text evidence_ids)) and Contract.text?(progress["text"], 512) and
      valid_refs?(progress["evidence_ids"], evidence)
  end

  defp check_progress(ledger, project, id, progress) do
    index = support_index(ledger, [%{"progress" => progress}])
    valid_progress?(progress, Map.get(index, {project, id}, []))
  end

  defp valid_refs?(ids, evidence) do
    is_list(ids) and length(ids) in 1..@max_refs and ids == Enum.sort(Enum.uniq(ids)) and
      Enum.all?(ids, fn id -> Enum.any?(evidence, &(&1["id"] == id)) end)
  end

  @doc "Replace an explicit plan using revision 0 for creation. Never dispatch work."
  def revise(ledger, project, id, expected, fields, now) do
    old = ledger["task_plans"][id]
    revision = if old, do: old["revision"], else: 0

    with true <- task?(ledger, project, id) || {:error, :unknown_task},
         true <- expected === revision || {:error, :stale_plan_revision},
         true <-
           Contract.keys?(fields, ~w(prerequisites progress)) || {:error, :invalid_task_plan},
         true <-
           valid_links?(ledger, project, id, fields["prerequisites"]) ||
             {:error, :invalid_prerequisites},
         true <-
           acyclic?(ledger["task_plans"], id, fields["prerequisites"]) ||
             {:error, :task_dependency_cycle},
         true <-
           check_progress(ledger, project, id, fields["progress"]) ||
             {:error, :invalid_progress_evidence},
         true <- Contract.sequence?(revision + 2) || {:error, :plan_revision_exhausted} do
      store_revision(old, fields, ledger, project, id, revision, now)
    end
  end

  @doc "Do not silently remove a prerequisite still referenced by another task."
  def removable?(ledger, id) do
    not Enum.any?(ledger["task_plans"], fn {_, row} -> id in row["prerequisites"] end)
  end

  @doc "Forget removed tasks; invalidate user progress when any source evidence is lost."
  def prune(ledger, now) do
    index = support_index(ledger, Map.values(ledger["task_plans"]))

    plans =
      ledger["task_plans"]
      |> Enum.reduce(%{}, fn {id, row}, acc ->
        project = row["project_id"]

        if task?(ledger, project, id) do
          next =
            prune_plan(row, index, project, id, now)

          Map.put(acc, id, next)
        else
          acc
        end
      end)

    Map.put(ledger, "task_plans", plans)
  end

  def rows(ledger, project, limit) do
    selected = get_in(ledger, ["intent", "selected", project, "task_id"])

    ledger["task_plans"]
    |> Map.values()
    |> Enum.filter(&(&1["project_id"] == project))
    |> Enum.sort_by(&{&1["task_id"] == selected, &1["updated_at_ms"], &1["task_id"]}, :desc)
    |> Enum.take(limit)
  end

  @doc "Compute readiness from explicit prerequisite states. It is advisory only."
  def view(ledger, project, limit) do
    Enum.map(rows(ledger, project, limit), &view_row(ledger, &1))
  end

  @doc false
  def for_task(ledger, project, id) do
    case ledger["task_plans"][id] do
      %{"project_id" => ^project} = row -> view_row(ledger, row)
      _ -> nil
    end
  end

  defp view_row(ledger, row) do
    tasks = ledger["intent"]["tasks"]
    waiting = Enum.reject(row["prerequisites"], &(tasks[&1]["status"] == "completed"))
    status = tasks[row["task_id"]]["status"]

    readiness =
      cond do
        status in ~w(completed abandoned deferred) -> "inactive"
        waiting != [] -> "waiting_for_prerequisites"
        status == "blocked" -> "user_blocked"
        true -> "ready"
      end

    refs = task_evidence(ledger, row) |> Enum.map(& &1["id"])

    Map.merge(row, %{
      "waiting_for" => waiting,
      "readiness" => readiness,
      "readiness_evidence_ids" => refs,
      "basis" => "user_asserted",
      "readiness_basis" => "derived_from_user_status"
    })
  end

  defp task_evidence(ledger, row) do
    Enum.map([row["task_id"] | row["prerequisites"]], fn id ->
      task = ledger["intent"]["tasks"][id]
      Evidence.new("user_task", row["project_id"], id, task["updated_at_ms"], task)
    end)
  end

  def evidence(ledger, project, rows) do
    index = support_index(ledger, rows)

    Enum.flat_map(rows, fn row ->
      data = Map.take(row, ~w(task_id project_id revision updated_at_ms prerequisites progress))
      plan = Evidence.new("task_plan", project, row["task_id"], row["updated_at_ms"], data)
      ids = get_in(row, ["progress", "evidence_ids"]) || []

      support =
        index
        |> Map.get({project, row["task_id"]}, [])
        |> Enum.filter(&(&1["id"] in ids))

      [plan | support] ++ task_evidence(ledger, row)
    end)
  end

  defp store_revision(old, fields, ledger, project, id, revision, now) do
    if old && Map.take(old, Map.keys(fields)) == fields do
      {:ok, ledger, old}
    else
      row =
        Map.merge(fields, %{
          "project_id" => project,
          "task_id" => id,
          "revision" => revision + 1,
          "updated_at_ms" => now
        })

      {:ok, put_in(ledger, ["task_plans", id], row), row}
    end
  end

  defp prune_plan(row, index, project, id, now) do
    if valid_progress?(row["progress"], Map.get(index, {project, id}, [])) do
      row
    else
      row
      |> Map.put("progress", nil)
      |> Map.put("updated_at_ms", now)
      |> Map.update!("revision", &(&1 + 1))
    end
  end
end
