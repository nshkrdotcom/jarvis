defmodule Jarvis.Journal.Retention do
  @moduledoc "Permanent admitted originals; per-class admission caps and storage outlook."
  import Jarvis.Journal.SQL
  @gib 1_073_741_824

  def policy("filesystem.events"), do: {"filesystem-originals", 4 * @gib}
  def policy("process.events"), do: {"workstation-originals", 4 * @gib}

  def install(db, descriptors) do
    descriptors
    |> Enum.map(fn d -> {elem(d.stream, 0), policy(d.representation)} end)
    |> Enum.uniq()
    |> Enum.each(fn {scope, {class, cap}} ->
      write(db, "retention_policy", [scope, class, cap])
    end)
  end

  def record(p, scope, id, _recorded_us) do
    {class, _} = policy(p.representation)
    [[rev, cap, used]] = query(p.db, "retention_capacity", [scope, class])
    [[size]] = query(p.db, "artifact_bytes", [scope, id])
    if used + size > cap, do: fail(:capacity)
    write(p.db, "retention_record", [scope, id, class, rev, size])
  end

  def visible?(p, scope, id), do: query(p.db, "retained_original", [scope, id]) == [[1]]

  def status(p, scope) do
    for [class, cap, mode, bytes, count] <- query(p.db, "retention_status", [scope]) do
      measurement = Jarvis.Journal.Budget.measure(p[:growth], {scope, class}, bytes, cap)
      Map.merge(measurement, %{class: class, cap: cap, mode: mode, bytes: bytes, count: count})
    end
  end
end
