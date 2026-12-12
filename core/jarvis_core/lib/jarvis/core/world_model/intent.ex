defmodule Jarvis.Core.WorldModel.Intent do
  @moduledoc "User-established goals, tasks, questions and corrections. No model grants authority."
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.{Evidence, Planning}

  @goal_status ~w(active deferred completed abandoned)
  @task_status ~w(accepted active blocked deferred completed abandoned)
  @selectable ~w(accepted active blocked)
  @question_status ~w(open resolved deferred)
  @limits %{"goals" => 128, "tasks" => 256, "questions" => 128, "corrections" => 128}

  def normalize(ledger) do
    Map.put_new(ledger, "intent", %{
      "goals" => %{},
      "tasks" => %{},
      "selected" => %{},
      "questions" => %{},
      "corrections" => %{}
    })
  end

  def valid?(ledger) do
    data = ledger["intent"]

    valid_intent_fields?(ledger, data) and not is_struct(data["selected"]) and
      map_size(data["selected"]) <= 256 and
      valid_selections?(data) and
      Enum.all?(data["corrections"], fn {id, row} ->
        case ledger["world_knowledge"][id] do
          %{"project_id" => project, "status" => "accepted"} -> project == row["project_id"]
          _ -> false
        end
      end)
  end

  defp common?(row) do
    Contract.id?(row["id"]) and Contract.id?(row["project_id"]) and
      Contract.sequence?(row["revision"]) and Contract.utc_ms?(row["created_at_ms"]) and
      Contract.utc_ms?(row["updated_at_ms"])
  end

  defp valid_row?("goals", row) do
    Contract.keys?(row, ~w(id project_id description status revision created_at_ms updated_at_ms)) and
      common?(row) and Contract.text?(row["description"], 512) and row["status"] in @goal_status
  end

  defp valid_row?("tasks", row) do
    Contract.keys?(
      row,
      ~w(id project_id goal_id description status progress revision created_at_ms updated_at_ms)
    ) and common?(row) and optional_id?(row["goal_id"]) and
      Contract.text?(row["description"], 512) and row["status"] in @task_status and
      optional_text?(row["progress"])
  end

  defp valid_row?("questions", row) do
    Contract.keys?(
      row,
      ~w(id project_id task_id text status resolution revision created_at_ms updated_at_ms)
    ) and common?(row) and optional_id?(row["task_id"]) and
      Contract.text?(row["text"], 512) and row["status"] in @question_status and
      if(row["status"] == "resolved",
        do: Contract.text?(row["resolution"], 512),
        else: is_nil(row["resolution"])
      )
  end

  defp valid_row?("corrections", row) do
    Contract.keys?(row, ~w(id project_id text revision created_at_ms updated_at_ms)) and
      common?(row) and Contract.text?(row["text"], 512)
  end

  defp optional_id?(nil), do: true
  defp optional_id?(value), do: Contract.id?(value)
  defp optional_text?(nil), do: true
  defp optional_text?(value), do: Contract.text?(value, 512)

  defp related?(_, nil, _), do: true
  defp related?(rows, id, project), do: match?(%{"project_id" => ^project}, rows[id])

  @doc "Frozen user-selected context, not a claim that work actually occurred."
  def context(ledger, project) do
    case get_in(ledger, ["intent", "selected", project]) do
      nil ->
        nil

      selection ->
        task = ledger["intent"]["tasks"][selection["task_id"]]
        goal = ledger["intent"]["goals"][task["goal_id"]]

        %{"task" => task, "goal" => goal, "selected_at_ms" => selection["selected_at_ms"]}
    end
  end

  def valid_context?(context, project) do
    Contract.keys?(context, ~w(task goal selected_at_ms)) and
      Contract.utc_ms?(context["selected_at_ms"]) and valid_row?("tasks", context["task"]) and
      context["task"]["project_id"] == project and context["task"]["status"] in @selectable and
      goal_matches?(context, project)
  end

  def attach(row, ledger, project) do
    case context(ledger, project) do
      nil -> row
      selected -> Map.put(row, "task_context", selected)
    end
  end

  @doc "Apply an exact trusted user command. Revisions protect edits against stale views."
  def apply(ledger, project, {:create, kind, id, fields}, now)
      when kind in ["goals", "tasks", "questions"] do
    fields = create_fields(kind, fields)
    rows = ledger["intent"][kind]

    with true <- is_map(fields) || {:error, :invalid_intent},
         true <- Contract.id?(id) || {:error, :invalid_intent_id},
         false <- Map.has_key?(rows, id),
         true <- map_size(rows) < @limits[kind] || {:error, :intent_limit} do
      row =
        Map.merge(fields, %{
          "id" => id,
          "project_id" => project,
          "revision" => 1,
          "created_at_ms" => now,
          "updated_at_ms" => now
        })

      put_row(ledger, kind, row)
    else
      true -> {:error, :duplicate_intent_id}
      {:error, _} = error -> error
    end
  end

  def apply(ledger, project, {:revise, kind, id, expected, fields}, now)
      when kind in ["goals", "tasks", "questions", "corrections"] do
    with %{"project_id" => ^project} = old <- ledger["intent"][kind][id],
         true <-
           (Contract.sequence?(expected) and old["revision"] == expected) ||
             {:error, :stale_intent_revision},
         true <- allowed_edit?(kind, fields) || {:error, :invalid_intent} do
      if Map.take(old, Map.keys(fields)) == fields do
        {:ok, ledger, old}
      else
        row =
          old
          |> Map.merge(fields)
          |> Map.put("updated_at_ms", now)
          |> Map.update!("revision", &(&1 + 1))

        put_row(ledger, kind, row)
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :unknown_intent}
    end
  end

  def apply(ledger, project, {:select, nil}, _) do
    {:ok, update_in(ledger, ["intent", "selected"], &Map.delete(&1, project)), nil}
  end

  def apply(ledger, project, {:select, id}, now) do
    case ledger["intent"]["tasks"][id] do
      %{"project_id" => ^project, "status" => status} when status in @selectable ->
        case ledger["intent"]["selected"][project] do
          %{"task_id" => ^id} = selection ->
            {:ok, ledger, selection}

          _ ->
            selection = %{"task_id" => id, "selected_at_ms" => now}
            {:ok, put_in(ledger, ["intent", "selected", project], selection), selection}
        end

      _ ->
        {:error, :task_not_selectable}
    end
  end

  def apply(ledger, project, {:correct, id, text}, now) do
    with %{"project_id" => ^project, "status" => "accepted"} <- ledger["world_knowledge"][id],
         true <- Contract.text?(text, 512) || {:error, :invalid_correction},
         false <- Map.has_key?(ledger["intent"]["corrections"], id),
         true <-
           map_size(ledger["intent"]["corrections"]) < @limits["corrections"] ||
             {:error, :intent_limit} do
      row = %{
        "id" => id,
        "project_id" => project,
        "text" => text,
        "revision" => 1,
        "created_at_ms" => now,
        "updated_at_ms" => now
      }

      put_row(ledger, "corrections", row)
    else
      true -> {:error, :already_corrected}
      {:error, _} = error -> error
      _ -> {:error, :unknown_interpretation}
    end
  end

  def apply(ledger, project, {:forget, kind, id}, _)
      when kind in ["goals", "tasks", "questions"] do
    with %{"project_id" => ^project} <- ledger["intent"][kind][id],
         :ok <- removable(ledger, project, kind, id) do
      next = update_in(ledger, ["intent", kind], &Map.delete(&1, id))

      next =
        forget_task(kind, next, project, id)

      {:ok, next, nil}
    else
      {:error, _} = error -> error
      _ -> {:error, :unknown_intent}
    end
  end

  def apply(_, _, _, _), do: {:error, :invalid_intent}

  defp removable(ledger, project, "tasks", id) do
    cond do
      get_in(ledger, ["intent", "selected", project, "task_id"]) == id ->
        {:error, :task_selected}

      Enum.any?(ledger["intent"]["questions"], fn {_, row} -> row["task_id"] == id end) ->
        {:error, :intent_has_dependents}

      not Planning.removable?(ledger, id) ->
        {:error, :intent_has_dependents}

      true ->
        :ok
    end
  end

  defp removable(ledger, _, "goals", id) do
    if Enum.any?(ledger["intent"]["tasks"], fn {_, row} -> row["goal_id"] == id end),
      do: {:error, :intent_has_dependents},
      else: :ok
  end

  defp removable(_, _, _, _), do: :ok

  defp scrub_task(row, project, id) do
    if row["project_id"] == project and get_in(row, ["task_context", "task", "id"]) == id,
      do: Map.delete(row, "task_context"),
      else: row
  end

  defp create_fields("goals", fields) do
    if Contract.keys?(fields, ["description"]), do: Map.put(fields, "status", "active")
  end

  defp create_fields("tasks", fields) do
    if Contract.keys?(fields, ~w(description goal_id)),
      do: Map.merge(fields, %{"status" => "accepted", "progress" => nil})
  end

  defp create_fields("questions", fields) do
    if Contract.keys?(fields, ~w(text task_id)),
      do: Map.merge(fields, %{"status" => "open", "resolution" => nil})
  end

  defp allowed_edit?("goals", fields),
    do: Contract.keys?(fields, ~w(description status))

  defp allowed_edit?("tasks", fields),
    do: Contract.keys?(fields, ~w(description status progress))

  defp allowed_edit?("questions", fields),
    do: Contract.keys?(fields, ~w(status resolution))

  defp allowed_edit?("corrections", fields),
    do: Contract.keys?(fields, ["text"])

  defp put_row(ledger, kind, row) do
    project = row["project_id"]
    data = ledger["intent"]

    valid =
      valid_row?(kind, row) and
        (kind != "tasks" or related?(data["goals"], row["goal_id"], project)) and
        (kind != "questions" or related?(data["tasks"], row["task_id"], project))

    if valid do
      next = put_in(ledger, ["intent", kind, row["id"]], row)

      next =
        if kind == "tasks" and row["status"] not in @selectable and
             get_in(data, ["selected", project, "task_id"]) == row["id"] do
          update_in(next, ["intent", "selected"], &Map.delete(&1, project))
        else
          next
        end

      {:ok, next, row}
    else
      {:error, :invalid_intent}
    end
  end

  def view(ledger, project) do
    data = ledger["intent"]

    Enum.reduce(Map.keys(@limits), %{"selected" => context(ledger, project)}, fn kind, acc ->
      rows =
        data[kind]
        |> Map.values()
        |> Enum.filter(&(&1["project_id"] == project))
        |> Enum.sort_by(&{&1["updated_at_ms"], &1["id"]}, :desc)

      Map.put(acc, kind, rows)
    end)
  end

  @doc false
  def scope_keys(ledger, projects) do
    data = ledger["intent"]
    kinds = Enum.sort(Map.keys(@limits))

    grouped =
      Enum.map(kinds, fn kind ->
        data[kind] |> Map.values() |> Enum.group_by(& &1["project_id"])
      end)

    Map.new(projects, fn project ->
      rows = Enum.map(grouped, &Enum.sort_by(Map.get(&1, project, []), fn r -> r["id"] end))
      {project, {data["selected"][project], rows}}
    end)
  end

  @doc "Bound a project projection while retaining its explicit selected context."
  def projection(ledger, project, limit) do
    view = view(ledger, project)

    Enum.reduce(Map.keys(@limits), view, fn kind, acc ->
      Map.update!(acc, kind, &Enum.take(&1, limit))
    end)
  end

  def evidence(project, view) do
    rows =
      for {collection, kind} <- [
            {"goals", "user_goal"},
            {"tasks", "user_task"},
            {"questions", "user_question"},
            {"corrections", "user_correction"}
          ],
          row <- view[collection],
          do: Evidence.new(kind, project, row["id"], row["updated_at_ms"], row)

    case view["selected"] do
      nil ->
        rows

      selection ->
        at =
          Enum.max([
            selection["selected_at_ms"],
            selection["task"]["updated_at_ms"],
            get_in(selection, ["goal", "updated_at_ms"]) || 0
          ])

        [Evidence.new("task_selection", project, selection["task"]["id"], at, selection) | rows]
    end
  end

  def prune(ledger) do
    update_in(ledger, ["intent", "corrections"], fn rows ->
      Map.filter(rows, fn {id, _} -> Map.has_key?(ledger["world_knowledge"], id) end)
    end)
  end

  def forget(ledger, project) do
    Enum.reduce(Map.keys(@limits), ledger, fn kind, acc ->
      update_in(acc, ["intent", kind], fn rows ->
        forget_project_rows(rows, project)
      end)
    end)
    |> update_in(["intent", "selected"], &Map.delete(&1, project))
  end

  defp valid_intent_fields?(ledger, data) do
    is_map(ledger["projects"]) and
      Contract.keys?(data, ~w(goals tasks selected questions corrections)) and
      valid_rows?(data, ledger) and
      Enum.all?(data["tasks"], fn {_, row} ->
        related?(data["goals"], row["goal_id"], row["project_id"])
      end) and
      Enum.all?(data["questions"], fn {_, row} ->
        related?(data["tasks"], row["task_id"], row["project_id"])
      end) and
      is_map(data["selected"])
  end

  defp goal_matches?(context, project) do
    case context["goal"] do
      nil ->
        is_nil(context["task"]["goal_id"])

      goal ->
        valid_row?("goals", goal) and goal["project_id"] == project and
          goal["id"] == context["task"]["goal_id"]
    end
  end

  defp scrub_sources(rows, project, id) do
    Map.new(rows, fn {source, row} -> {source, scrub_task(row, project, id)} end)
  end

  defp forget_project_rows(rows, project) do
    Map.reject(rows, fn {_, row} -> row["project_id"] == project end)
  end

  defp valid_selections?(data) do
    Enum.all?(data["selected"], fn {project, selection} ->
      Contract.keys?(selection, ~w(task_id selected_at_ms)) and
        Contract.utc_ms?(selection["selected_at_ms"]) and
        case data["tasks"][selection["task_id"]] do
          %{"project_id" => ^project, "status" => status} -> status in @selectable
          _ -> false
        end
    end)
  end

  defp forget_task(kind, next, project, id) do
    if kind == "tasks" do
      next
      |> update_in(["episodes"], &Enum.map(&1, fn row -> scrub_task(row, project, id) end))
      |> update_in(["open_focus"], fn rows ->
        scrub_sources(rows, project, id)
      end)
    else
      next
    end
  end

  defp valid_rows?(data, ledger) do
    Enum.all?(@limits, fn {kind, limit} ->
      rows = data[kind]

      is_map(rows) and not is_struct(rows) and map_size(rows) <= limit and
        Enum.all?(rows, fn {id, row} ->
          valid_row?(kind, row) and id == row["id"] and
            Map.has_key?(ledger["projects"], row["project_id"])
        end)
    end)
  end
end
