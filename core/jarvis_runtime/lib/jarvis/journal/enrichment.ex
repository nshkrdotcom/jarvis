defmodule Jarvis.Journal.Enrichment do
  @moduledoc "Durable OCR, VLM, and optional transcription over committed originals."
  alias Jarvis.Journal.Evidence

  @type operation :: :ocr | :vision | :transcribe

  # Deferred integration requirement: persist immutable original/part/digest + operation + route
  # identity as demand; allocate physical model capacity only to VLM/STT.
  # Demand and results live in the existing journal, never a second database.
  def prepare(p, scope, grants, original, operation)
      when operation in [:ocr, :vision, :transcribe] do
    case Jarvis.Journal.SQL.snapshot(p.db, fn ->
           Evidence.fence!(p, scope)

           Evidence.authorized?(p, scope, original, grants, "interpret")
         end) do
      {:ok, true} -> {:error, :enrichment_not_implemented}
      {:ok, _} -> {:error, :denied}
      error -> error
    end
  end

  # Deferred integration requirement: verify original digest, region/time offsets, route identity,
  # current guard, scope epoch, exact attempt, and returned provider receipt.
  # Publish derived evidence and lineage, advance wanted, never replace bytes.
  def settle(_p, _scope, _grants, _job, _result), do: {:error, :enrichment_not_implemented}
end
