defmodule Jarvis.Journal.Enrichment do
  @moduledoc "Durable OCR, VLM, and optional transcription over committed originals."
  alias Jarvis.Journal.Evidence

  @type operation :: :ocr | :vision | :transcribe

  # TODO(sprint): persist immutable original/part/digest + operation + route
  # identity as demand; allocate physical model capacity only to VLM/STT.
  # Demand and results live in the existing journal, never a second database.
  def prepare(p, scope, grants, original, operation)
      when operation in [:ocr, :vision, :transcribe] do
    Jarvis.Journal.SQL.snapshot(p.db, fn ->
      Evidence.fence!(p, scope)

      if Evidence.authorized?(p, scope, original, grants, "interpret"),
        do: Jarvis.Journal.SQL.fail(:enrichment_not_implemented),
        else: Jarvis.Journal.SQL.fail(:denied)
    end)
  end

  # TODO(sprint): verify original digest, region/time offsets, route identity,
  # current guard, scope epoch, exact attempt, and returned provider receipt.
  # Publish derived evidence and lineage, advance wanted, never replace bytes.
  def settle(_p, _scope, _grants, _job, _result), do: {:error, :enrichment_not_implemented}
end
