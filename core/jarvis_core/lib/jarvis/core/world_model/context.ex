defmodule Jarvis.Core.WorldModel.Context do
  @moduledoc """
  Compile a deliberately small local-brief context from retained records.
  Live heartbeat changes, job reservation and receipt settlement do not change
  this context. Changes to selected evidence or scan freshness invalidate it.
  """

  def compile(view) do
    selected =
      for kind <- ~w(enrollment project_scan activity_episode review_session checkpoint reminder),
          row = latest(view["evidence"], kind),
          do: row

    scan = Enum.find(view["assertions"], &(&1["predicate"] == "project.scan"))

    %{
      "scan_freshness" => scan["freshness"],
      "project_id" => view["project_id"],
      "evidence" => selected,
      "questions" => view["questions"]
    }
  end

  defp latest(evidence, kind) do
    evidence
    |> Enum.filter(&(&1["kind"] == kind))
    |> Enum.max_by(&{&1["observed_at_ms"], &1["id"]}, fn -> nil end)
  end
end
