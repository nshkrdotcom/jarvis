defmodule Jarvis.Core.WorldModel.Query do
  @moduledoc "Pure, bounded queries against a single returned project projection."
  alias Jarvis.Contract

  @doc "Resolve references in this projection, rejecting missing or cross-project evidence."
  def resolve(%{"project_id" => project, "evidence" => evidence}, ids)
      when is_list(evidence) and is_list(ids) and length(ids) in 1..8 do
    index = Map.new(evidence, &{&1["id"], &1})

    if Contract.id?(project) and Enum.uniq(ids) == ids and
         Enum.all?(ids, fn id ->
           Contract.id?(id) and match?(%{"project_id" => ^project}, index[id])
         end) do
      {:ok, Enum.map(ids, &Map.fetch!(index, &1))}
    else
      {:error, :unknown_evidence}
    end
  end

  def resolve(_, _), do: {:error, :unknown_evidence}

  @doc "Dated evidence, newest first, within the supplied projection's retention window."
  def timeline(%{"evidence" => evidence}) do
    evidence
    |> Enum.filter(&is_integer(&1["observed_at_ms"]))
    |> Enum.sort_by(&{&1["observed_at_ms"], &1["id"]}, :desc)
  end
end
