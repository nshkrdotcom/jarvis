defmodule Jarvis.Core.WorldModel.ResourceHistory do
  @moduledoc "Bounded material resource metadata and source observations, never superseded excerpt text."
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.{Evidence, Intent, Temporal}

  @limit 128
  @kinds ~w(resource_revision resource_focus)

  def normalize(ledger), do: Map.put_new(ledger, "resource_history", [])

  def valid?(ledger) do
    rows = ledger["resource_history"]

    is_list(rows) and length(rows) <= 2 * @limit and
      Enum.all?(rows, &valid_row?(ledger, &1)) and
      Enum.uniq_by(rows, & &1["id"]) == rows and
      Enum.all?(@kinds, fn kind -> Enum.count(rows, &(&1["kind"] == kind)) <= @limit end)
  end

  defp valid_row?(ledger, row) do
    Contract.keys?(row, ~w(id kind project_id record_id observed_at_ms data)) and
      row["kind"] in @kinds and Contract.id?(row["record_id"]) and
      Contract.utc_ms?(row["observed_at_ms"]) and
      row["id"] == Contract.digest(Map.delete(row, "id")) and
      valid_resource?(ledger, row) and valid_data?(row, ledger["resources"][row["record_id"]]) and
      retained?(ledger, row)
  end

  defp valid_data?(%{"kind" => "resource_revision", "data" => data}, resource) do
    Contract.keys?(data, ~w(kind label revision reported_at_ms superseded_by)) and
      common?(data, resource) and Contract.utc_ms?(data["reported_at_ms"]) and
      Contract.sequence?(data["superseded_by"]) and data["superseded_by"] > data["revision"] and
      data["superseded_by"] <= resource["revision"]
  end

  defp valid_data?(
         %{"kind" => "resource_focus", "data" => data, "project_id" => project},
         resource
       ) do
    is_map(data) and
      Contract.keys?(Map.delete(data, "task_context"), ~w(kind label revision source_id)) and
      common?(data, resource) and Contract.id?(data["source_id"]) and
      (not Map.has_key?(data, "task_context") or
         Intent.valid_context?(data["task_context"], project))
  end

  defp common?(data, resource) do
    data["kind"] == resource["kind"] and data["label"] == resource["label"] and
      Contract.sequence?(data["revision"]) and data["revision"] <= resource["revision"]
  end

  defp valid_resource?(ledger, row) do
    project = row["project_id"]
    match?(%{"project_id" => ^project}, ledger["resources"][row["record_id"]])
  end

  defp retained?(ledger, row) do
    project = row["project_id"]
    task = get_in(row, ["data", "task_context", "task", "id"])

    match?(%{"project_id" => ^project}, ledger["resources"][row["record_id"]]) and
      (is_nil(task) or match?(%{"project_id" => ^project}, ledger["intent"]["tasks"][task]))
  end

  def prune(ledger) do
    update_in(
      ledger,
      ["resource_history"],
      &Enum.filter(&1, fn row -> retained?(ledger, row) end)
    )
  end

  def clear(ledger, project) do
    update_in(
      ledger,
      ["resource_history"],
      &Enum.reject(&1, fn row -> row["project_id"] == project end)
    )
  end

  def revision(ledger, row, next, now) do
    data =
      row
      |> Map.take(~w(kind label revision))
      |> Map.put("reported_at_ms", row["observed_at_ms"])
      |> Map.put("superseded_by", next["revision"])

    insert(ledger, Evidence.new("resource_revision", row["project_id"], row["id"], now, data))
  end

  defp insert(ledger, evidence) do
    update_in(ledger, ["resource_history"], fn rows ->
      {same, other} = Enum.split_with(rows, &(&1["kind"] == evidence["kind"]))
      Enum.take(Enum.uniq_by([evidence | same], & &1["id"]), @limit) ++ other
    end)
  end

  @doc false
  def current?(ledger, project, id, revision) do
    match?(%{"project_id" => ^project, "revision" => ^revision}, ledger["resources"][id])
  end

  @doc "Capture only material final source transitions in a committed observation batch."
  def capture(ledger, previous, world, mono, wall) do
    Enum.reduce(world.streams, ledger, fn {source, stream}, acc ->
      old = previous.streams[source]

      if resource_binding(old) != resource_binding(stream) do
        capture_focus(ledger, source, stream, mono, wall, acc)
      else
        acc
      end
    end)
  end

  defp resource_binding(stream),
    do: {stream.generation, stream.missing, stream.resource, stream.resource_at_ms}

  def active(ledger, world, project, mono, wall) do
    for {source, stream} <- Enum.sort(world.streams),
        stream.project_id == project,
        evidence = live(ledger, source, stream, mono, wall, "live_resource"),
        not is_nil(evidence),
        do: evidence
  end

  defp live(
         ledger,
         source,
         %{
           generation: generation,
           session: :active,
           engaged: true,
           project_id: project,
           resource: {id, revision},
           resource_at_ms: at
         },
         mono,
         wall,
         kind
       )
       when not is_nil(generation) and is_integer(at) do
    if current?(ledger, project, id, revision) do
      data =
        ledger["resources"][id]
        |> Map.take(~w(kind label revision))
        |> Map.put("source_id", source)

      Evidence.new(kind, project, id, max(0, wall + at - mono), data)
    end
  end

  defp live(_, _, _, _, _, _), do: nil

  def rows(ledger, project, limit) do
    ledger["resource_history"]
    |> Enum.filter(&(&1["project_id"] == project))
    |> Temporal.recent("observed_at_ms", limit)
  end

  def capacity(ledger) do
    Map.new(@kinds, fn kind ->
      {kind,
       %{
         "retained" => Enum.count(ledger["resource_history"], &(&1["kind"] == kind)),
         "limit" => @limit
       }}
    end)
  end

  defp capture_focus(ledger, source, stream, mono, wall, acc) do
    case live(ledger, source, stream, mono, wall, "resource_focus") do
      nil ->
        acc

      row ->
        data = Intent.attach(row["data"], ledger, row["project_id"])

        insert(
          acc,
          Evidence.new(
            row["kind"],
            row["project_id"],
            row["record_id"],
            row["observed_at_ms"],
            data
          )
        )
    end
  end
end
