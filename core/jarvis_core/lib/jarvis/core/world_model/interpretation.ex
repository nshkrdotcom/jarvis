defmodule Jarvis.Core.WorldModel.Interpretation do
  @moduledoc """
  Validate an evidence-linked hypothesis against an exact supplied projection.
  This is a volatile annotation contract, not a fact admission API. No model
  output is automatically persisted, executed or promoted into assertions.
  """
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.Query

  def hypothesis(%{"project_id" => project} = view, candidate) do
    with true <- Contract.keys?(candidate, ~w(statement evidence_ids)),
         true <- Contract.text?(candidate["statement"], 1024),
         {:ok, _} <- Query.resolve(view, candidate["evidence_ids"]) do
      annotation = %{
        "kind" => "hypothesis",
        "project_id" => project,
        "statement" => candidate["statement"],
        "evidence_ids" => Enum.sort(candidate["evidence_ids"]),
        "status" => "unverified"
      }

      {:ok, Map.put(annotation, "id", Contract.digest(annotation))}
    else
      _ -> {:error, :invalid_hypothesis}
    end
  end

  def hypothesis(_, _), do: {:error, :invalid_hypothesis}
end
