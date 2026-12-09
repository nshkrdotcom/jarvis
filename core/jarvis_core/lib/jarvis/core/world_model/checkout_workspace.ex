defmodule Jarvis.Core.WorldModel.CheckoutWorkspace do
  @moduledoc "Trusted checkout identity and changed-resource membership, not measured editor focus."
  alias Jarvis.{Contract, Observation}

  def normalize(ledger), do: Map.put_new(ledger, "checkout_workspace", %{})

  def manifest?(data) do
    Contract.keys?(data, [:project_id, :head, :resources, :complete]) and
      Contract.id?(data.project_id) and (is_nil(data.head) or Observation.revision?(data.head)) and
      is_list(data.resources) and length(data.resources) <= 2048 and
      Enum.all?(data.resources, &Contract.id?/1) and
      Enum.sort(Enum.uniq(data.resources)) == data.resources and
      is_boolean(data.complete)
  end

  def valid?(ledger) do
    is_map(ledger["checkout_workspace"]) and
      Enum.all?(ledger["checkout_workspace"], fn {project, row} ->
        Map.has_key?(ledger["projects"], project) and
          Contract.keys?(row, ~w(head resources complete observed_at_ms clean_at_ms)) and
          manifest?(%{
            project_id: project,
            head: row["head"],
            resources: row["resources"],
            complete: row["complete"]
          }) and
          Contract.utc_ms?(row["observed_at_ms"]) and
          (is_nil(row["clean_at_ms"]) or Contract.utc_ms?(row["clean_at_ms"]))
      end)
  end

  def admit(ledger, data, now) do
    before = ledger["checkout_workspace"][data.project_id]
    material = %{"head" => data.head, "resources" => data.resources, "complete" => data.complete}

    if is_map(before) and Map.take(before, Map.keys(material)) == material do
      ledger
    else
      clean =
        if data.complete and data.resources == [], do: now, else: before && before["clean_at_ms"]

      row = Map.merge(material, %{"observed_at_ms" => now, "clean_at_ms" => clean})
      put_in(ledger, ["checkout_workspace", data.project_id], row)
    end
  end

  def active?(ledger, row) do
    case ledger["checkout_workspace"][row["project_id"]] do
      %{"complete" => true, "resources" => ids} -> row["record_id"] in ids
      _ -> true
    end
  end

  def repeat_after_clean?(ledger, project, previous) do
    case ledger["checkout_workspace"][project] do
      %{"clean_at_ms" => time} when is_integer(time) -> previous["observed_at_ms"] < time
      _ -> false
    end
  end
end
