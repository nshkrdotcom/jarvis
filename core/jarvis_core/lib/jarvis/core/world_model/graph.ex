defmodule Jarvis.Core.WorldModel.Graph do
  @moduledoc """
  JSON-safe graph vocabulary for a read-side projection. Entities identify
  records; assertions distinguish unknowns, recorded facts and derivations.
  Neither relations nor assertions convey execution authority.
  """
  alias Jarvis.Contract

  @doc false
  def entity(kind, scope, record_id) do
    %{
      "id" => Contract.digest({:entity, kind, scope, record_id}),
      "kind" => kind,
      "record_id" => record_id
    }
  end

  @doc false
  def assertion(subject, predicate, value, basis, freshness, evidence) do
    row = %{
      "subject_id" => subject["id"],
      "predicate" => predicate,
      "value" => value,
      "basis" => basis,
      "freshness" => freshness,
      "evidence_ids" => refs(evidence)
    }

    Map.put(row, "id", Contract.digest(row))
  end

  @doc false
  def relation(from, predicate, to, evidence) do
    row = %{
      "from_id" => from["id"],
      "predicate" => predicate,
      "to_id" => to["id"],
      "evidence_ids" => refs(evidence)
    }

    Map.put(row, "id", Contract.digest(row))
  end

  @doc false
  def refs(evidence), do: Enum.map(evidence, & &1["id"]) |> Enum.uniq() |> Enum.sort()
end
