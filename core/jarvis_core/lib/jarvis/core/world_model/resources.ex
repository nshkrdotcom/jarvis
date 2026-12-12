defmodule Jarvis.Core.WorldModel.Resources do
  @moduledoc """
  Host-enrolled logical resources and reviewed, bounded excerpt evidence.
  No filesystem paths, discovery, direct IO or model-granted authority.
  A new reported revision invalidates the old excerpt and its interpretations.
  """
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.{Evidence, Intent, ResourceHistory}

  @limit 128
  @kinds ~w(document file workspace)
  @max_excerpt 2_048

  def normalize(ledger), do: Map.put_new(ledger, "resources", %{})

  def valid?(ledger) do
    rows = ledger["resources"]

    is_map(rows) and not is_struct(rows) and map_size(rows) <= @limit and
      Enum.all?(rows, fn {id, row} ->
        valid_row?(row) and row["id"] == id and
          Map.has_key?(ledger["projects"], row["project_id"]) and
          (is_nil(row["excerpt"]) or
             (valid_excerpt?(row, id) and
                valid_operation?(ledger, row)))
      end)
  end

  defp valid_operation?(ledger, row) do
    operation = row["excerpt"]["data"]["operation_id"]
    project = row["project_id"]
    id = row["id"]
    revision = row["revision"]

    match?(
      %{
        "type" => "resource.read",
        "project_id" => ^project,
        "status" => "verified",
        "resource_ref" => %{"resource_id" => ^id, "revision" => ^revision}
      },
      get_in(ledger, ["jobs", operation])
    ) and match?(%{"status" => "verified"}, get_in(ledger, ["receipts", operation]))
  end

  defp valid_row?(row) do
    Contract.keys?(row, ~w(id project_id kind label revision observed_at_ms excerpt)) and
      Contract.id?(row["id"]) and Contract.id?(row["project_id"]) and
      row["kind"] in @kinds and Contract.text?(row["label"], 128) and
      Contract.sequence?(row["revision"]) and Contract.utc_ms?(row["observed_at_ms"])
  end

  def valid_evidence?(row) do
    Contract.keys?(row, ~w(id kind project_id record_id observed_at_ms data)) and
      row["kind"] == "resource_excerpt" and Contract.id?(row["project_id"]) and
      Contract.id?(row["record_id"]) and Contract.utc_ms?(row["observed_at_ms"]) and
      valid_data?(row["data"], row["project_id"]) and
      row["id"] == Contract.digest(Map.delete(row, "id"))
  end

  defp valid_data?(data, project) when is_map(data) do
    Contract.keys?(Map.delete(data, "task_context"), ~w(revision text operation_id label kind)) and
      data["kind"] in @kinds and Contract.text?(data["label"], 128) and
      Contract.sequence?(data["revision"]) and Contract.id?(data["operation_id"]) and
      Contract.text?(data["text"], @max_excerpt) and
      (not Map.has_key?(data, "task_context") or
         Intent.valid_context?(data["task_context"], project))
  end

  defp valid_data?(_, _), do: false

  def enroll(ledger, project, id, kind, label, revision, now) do
    row = %{
      "id" => id,
      "project_id" => project,
      "kind" => kind,
      "label" => label,
      "revision" => revision,
      "observed_at_ms" => now,
      "excerpt" => nil
    }

    existing = ledger["resources"][id]

    cond do
      not valid_row?(row) ->
        {:error, :invalid_resource}

      existing &&
          Map.take(existing, ~w(id project_id kind label revision)) ==
            Map.take(row, ~w(id project_id kind label revision)) ->
        {:ok, ledger, public(existing)}

      existing ->
        {:error, :resource_conflict}

      map_size(ledger["resources"]) >= @limit ->
        {:error, :resource_limit}

      true ->
        {:ok, put_in(ledger, ["resources", id], row), public(row)}
    end
  end

  def observe(ledger, project, id, revision, now) do
    case ledger["resources"][id] do
      %{"project_id" => ^project, "revision" => previous} = row ->
        cond do
          not Contract.sequence?(revision) or revision < previous ->
            {:error, :stale_resource_revision}

          revision == previous ->
            {:ok, ledger, public(row)}

          true ->
            next =
              Map.merge(row, %{"revision" => revision, "observed_at_ms" => now, "excerpt" => nil})

            ledger = ResourceHistory.revision(ledger, row, next, now)
            {:ok, put_in(ledger, ["resources", id], next), public(next)}
        end

      _ ->
        {:error, :unknown_resource}
    end
  end

  def arguments(ledger, project, id) do
    case ledger["resources"][id] do
      %{"project_id" => ^project, "revision" => revision, "excerpt" => nil} ->
        {:ok, %{"project_id" => project, "resource_id" => id, "revision" => revision}}

      %{"project_id" => ^project} ->
        {:error, :resource_already_read}

      _ ->
        {:error, :unknown_resource}
    end
  end

  def check_read(ledger, args) do
    with {:ok, current} <- arguments(ledger, args["project_id"], args["resource_id"]) do
      if current == args, do: :ok, else: {:error, :stale_resource_revision}
    end
  end

  def valid_result?(result, revision) do
    Contract.keys?(result, ~w(revision text)) and result["revision"] == revision and
      Contract.text?(result["text"], @max_excerpt)
  end

  def record(ledger, args, result, operation, task_context, now) do
    with :ok <- check_read(ledger, args),
         true <- valid_result?(result, args["revision"]) || {:error, :invalid_resource_result} do
      id = args["resource_id"]
      row = ledger["resources"][id]

      data =
        Map.merge(result, Map.take(row, ~w(label kind))) |> Map.put("operation_id", operation)

      data = if task_context, do: Map.put(data, "task_context", task_context), else: data
      evidence = Evidence.new("resource_excerpt", args["project_id"], id, now, data)
      {:ok, put_in(ledger, ["resources", id, "excerpt"], evidence)}
    end
  end

  def retained?(ledger, evidence) do
    get_in(ledger, ["resources", evidence["record_id"], "excerpt"]) == evidence
  end

  def forget(ledger, project, id) do
    case ledger["resources"][id] do
      %{"project_id" => ^project} ->
        next =
          ledger
          |> update_in(["resources"], &Map.delete(&1, id))
          |> update_in(["jobs"], fn jobs ->
            retire_resource_jobs(jobs, project, id)
          end)

        {:ok, next, nil}

      _ ->
        {:error, :unknown_resource}
    end
  end

  def forget_project(ledger, project) do
    update_in(
      ledger,
      ["resources"],
      &Map.reject(&1, fn {_, row} -> row["project_id"] == project end)
    )
  end

  def clear_history(ledger, project) do
    update_in(ledger, ["resources"], fn rows ->
      Map.new(rows, fn {id, row} ->
        {id, if(row["project_id"] == project, do: Map.put(row, "excerpt", nil), else: row)}
      end)
    end)
  end

  # Explicit task forgetting also removes excerpts with the deleted frozen context.
  def prune(ledger) do
    update_in(ledger, ["resources"], fn rows ->
      Map.new(rows, fn {id, row} ->
        task = get_in(row, ["excerpt", "data", "task_context", "task", "id"])

        {id,
         if(task && not Map.has_key?(ledger["intent"]["tasks"], task),
           do: Map.put(row, "excerpt", nil),
           else: row
         )}
      end)
    end)
  end

  def rows(ledger, project) do
    ledger["resources"]
    |> Map.values()
    |> Enum.filter(&(&1["project_id"] == project))
    |> Enum.sort_by(&{&1["observed_at_ms"], &1["id"]}, :desc)
  end

  def view(ledger, project), do: Enum.map(rows(ledger, project), &public/1)

  defp public(row) do
    row
    |> Map.delete("excerpt")
    |> Map.put("excerpt_evidence_id", get_in(row, ["excerpt", "id"]))
  end

  def evidence(row) do
    metadata =
      Evidence.new(
        "resource_metadata",
        row["project_id"],
        row["id"],
        row["observed_at_ms"],
        Map.take(row, ~w(kind label revision))
      )

    [metadata | List.wrap(row["excerpt"])]
  end

  def question_id(project, id, revision),
    do: Contract.digest({:resource_excerpt, project, id, revision})

  def questions(ledger, rows) do
    ids = MapSet.new(rows, &question_id(&1["project_id"], &1["id"], &1["revision"]))

    attempts =
      Enum.reduce(ledger["jobs"], %{}, fn {_, job}, acc ->
        id = job["world_question"]

        if MapSet.member?(ids, id) do
          keep_latest_job(acc, id, job)
        else
          acc
        end
      end)

    Enum.map(rows, fn row ->
      id = question_id(row["project_id"], row["id"], row["revision"])
      question(row, id, attempts[id])
    end)
  end

  defp question(row, id, attempt) do
    status =
      cond do
        row["excerpt"] -> "resolved"
        attempt && attempt["status"] in ~w(pending running) -> "acquiring"
        attempt -> "deferred"
        true -> "open"
      end

    %{
      "id" => id,
      "question_id" => id,
      "kind" => "resource_excerpt",
      "resource_id" => row["id"],
      "revision" => row["revision"],
      "basis" => "derived",
      "evidence_ids" => [hd(evidence(row))["id"]],
      "status" => status,
      "last_operation_id" => if(attempt, do: attempt["id"], else: nil),
      "resolution_evidence_ids" => if(row["excerpt"], do: [row["excerpt"]["id"]], else: [])
    }
  end

  defp valid_excerpt?(row, id) do
    valid_evidence?(row["excerpt"]) and
      row["excerpt"]["record_id"] == id and
      row["excerpt"]["project_id"] == row["project_id"] and
      row["excerpt"]["data"]["revision"] == row["revision"] and
      row["excerpt"]["data"]["label"] == row["label"] and
      row["excerpt"]["data"]["kind"] == row["kind"]
  end

  defp retire_resource_jobs(jobs, project, id) do
    Map.new(jobs, fn {job_id, job} ->
      if job["project_id"] == project and
           get_in(job, ["resource_ref", "resource_id"]) == id do
        {job_id,
         Map.take(job, ~w(id digest intent status managed_read))
         |> Map.put("status", "deleted")}
      else
        {job_id, job}
      end
    end)
  end

  defp keep_latest_job(acc, id, job) do
    Map.update(acc, id, job, fn previous ->
      if {job["created_at_ms"], job["id"]} > {previous["created_at_ms"], previous["id"]},
        do: job,
        else: previous
    end)
  end
end
