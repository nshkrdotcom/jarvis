defmodule Jarvis.Core.WorldModel.Temporal do
  @moduledoc "Pure temporal policy for projected evidence; no clock reads."
  @scan_ttl_ms 300_000

  def scan_freshness(nil, _, _), do: "unknown"

  def scan_freshness(scan, marked_stale, now) do
    age = now - scan["scanned_at_ms"]
    if marked_stale == true or age < 0 or age > @scan_ttl_ms, do: "stale", else: "current"
  end

  @doc false
  def recent(rows, timestamp, limit) do
    sorted = Enum.sort_by(rows, &{&1[timestamp] || -1, &1["id"]}, :desc)
    {Enum.take(sorted, limit), length(sorted) > limit}
  end
end
