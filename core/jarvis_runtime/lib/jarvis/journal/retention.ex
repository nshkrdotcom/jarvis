defmodule Jarvis.Journal.Retention do
  @moduledoc "Persist admission holding periods, hard capacity and exact ordinary expiry."
  import Jarvis.Journal.SQL
  @day 86_400_000_000
  @gib 1_073_741_824

  # Each original belongs to a single class. A retry cannot extend its deadline.
  def policy("desktop.events"), do: {"native-events", 7 * @day, 16 * @gib}
  def policy("desktop.measured"), do: {"native-measured", nil, 2 * @gib}
  def policy("editor.text"), do: {"editor-snapshots", 30 * @day, 2 * @gib}
  def policy("editor.measured"), do: {"editor-measured", nil, @gib}
  def policy(rep) when is_binary(rep), do: {"selected-originals", nil, 2 * @gib}

  def install(db, descriptors) do
    descriptors
    |> Enum.map(fn d ->
      {elem(d.stream, 0), policy(d.representation)}
    end)
    |> Enum.uniq()
    |> Enum.each(fn {scope, {class, ttl, cap}} ->
      write(db, "retention_policy", [scope, class, ttl, cap])
    end)
  end

  def record(p, scope, id, recorded_us) do
    {class, _, _} = policy(p.representation)
    [[rev, ttl, cap, used]] = query(p.db, "retention_capacity", [scope, class])
    [[size]] = query(p.db, "artifact_bytes", [scope, id])
    if used + size > cap, do: fail(:capacity)
    # The admission timestamp is the first eligible recorded time. No expiry
    # is effected until a separately validated protected clock supplies a cut.
    expiry = if ttl, do: recorded_us + ttl
    write(p.db, "retention_record", [scope, id, class, rev, expiry, size])
  end

  # One protected time sample per bounded operation. A later deadline does
  # not require another host round-trip for every candidate row.
  def sample(p, scope) do
    result = snapshot(p.db, fn -> query(p.db, "next_deadline", [scope]) end)

    sampled =
      case result do
        {:ok, [[deadline]]} when is_integer(deadline) -> clock(p, deadline)
        {:ok, [[nil]]} -> :not_needed
        _ -> {:error, :clock_uncertain}
      end

    Map.put(p, :retention_sample, sampled)
  end

  def visible?(p, scope, id), do: visibility(p, scope, id) == :visible

  def visibility(p, scope, id) do
    case query(p.db, "retention_deadline", [scope, id]) do
      [] ->
        :visible

      [[nil, _]] ->
        :visible

      [[_, 1]] ->
        :visible

      [[deadline, 0]] ->
        result =
          case Map.fetch(p, :retention_sample) do
            {:ok, sampled} -> sampled
            :error -> clock(p, deadline)
          end

        deadline_visibility(result, deadline)
    end
  end

  def status(p, scope) do
    query(p.db, "retention_status", [scope])
  end

  def preview(p, cut) do
    transaction(p.db, fn -> query(p.db, "expiry_preview", [cut]) end)
  end

  def expire(p, scope) do
    sampled = sample(p, scope)

    transaction(p.db, fn ->
      case sampled.retention_sample do
        {:ok, cut} ->
          roots = Enum.map(query(p.db, "retention_due", [scope, cut]), &hd/1)

          expire_roots(roots, p, scope)

        _ ->
          :idle
      end
    end)
  end

  defp clock(%{expiry_clock: clock}, deadline) when is_function(clock, 1), do: clock.(deadline)
  defp clock(_, _), do: {:error, :clock_uncertain}

  defp deadline_visibility(result, deadline) do
    case result do
      {:ok, cut} when cut < deadline -> :visible
      {:ok, _} -> :expired
      _ -> :clock_uncertain
    end
  end

  defp expire_roots(roots, p, scope) do
    if roots == [],
      do: :idle,
      else: Jarvis.Journal.Restriction.withdraw(p.db, scope, roots, :expired)
  end
end
