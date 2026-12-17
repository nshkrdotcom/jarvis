defmodule Jarvis.Journal.Retention do
  @moduledoc "Permanent admitted originals; per-class admission caps and storage outlook."
  import Jarvis.Journal.SQL
  @gib 1_073_741_824

  # Class budgets pause admission; they never evict committed originals.
  def policy("desktop.events"), do: {"native-events", nil, 16 * @gib}
  def policy("desktop.content"), do: {"native-content", nil, 4 * @gib}
  def policy("desktop.visual"), do: {"native-visual", nil, 16 * @gib}
  def policy("workspace.events"), do: {"guest-work", nil, 4 * @gib}
  def policy("audio.chunks"), do: {"audio-originals", nil, 4 * @gib}
  def policy("desktop.measured"), do: {"native-measured", nil, 2 * @gib}
  def policy("editor.text"), do: {"editor-snapshots", nil, 2 * @gib}
  def policy("editor.measured"), do: {"editor-measured", nil, @gib}

  def policy(rep) when rep in ~w(browser.navigation browser.interaction browser.document),
    do: {"browser-originals", nil, 4 * @gib}

  def policy(rep) when rep in ~w(filesystem.events filesystem.content),
    do: {"filesystem-originals", nil, 4 * @gib}

  def policy(rep)
      when rep in ~w(shell.events repository.events runner.events agent.events desktop.explorer desktop.document),
      do: {"workstation-originals", nil, 4 * @gib}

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

  # Legacy classes keep their admitted holding periods. Only the old schema
  # permits a non-null deadline. New profile classes never sample a clock.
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
        :unavailable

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

  defp clock(%{expiry_clock: clock}, deadline) when is_function(clock, 1), do: clock.(deadline)
  defp clock(_, _), do: {:error, :clock_uncertain}

  defp deadline_visibility(result, deadline) do
    case result do
      {:ok, cut} when cut < deadline -> :visible
      {:ok, _} -> :expired
      _ -> :clock_uncertain
    end
  end

  def status(p, scope) do
    for [class, ttl, cap, mode, bytes, count] <- query(p.db, "retention_status", [scope]) do
      measurement = Jarvis.Journal.Budget.measure(p[:growth], {scope, class}, bytes, cap, ttl)

      Map.merge(measurement, %{
        class: class,
        ttl_us: ttl,
        cap: cap,
        mode: mode,
        bytes: bytes,
        count: count
      })
    end
  end

  def preview(p, cut) when is_integer(cut) and cut >= 0 do
    snapshot(p.db, fn ->
      basis = Jarvis.Journal.Evidence.stopped_basis!(p)
      due = query(p.db, "expiry_preview", [cut])
      affected = affected_count(p.db, due, cut)
      digest = Jarvis.Journal.Evidence.digest({basis, cut, due, affected})
      %{due: due, affected: affected, digest: digest}
    end)
  end

  defp affected_count(_, [], _), do: 0

  defp affected_count(db, _, cut) do
    [[count]] = query(db, "expiry_affected", [cut])
    count
  end

  @doc "Ordinary processing never withdraws originals."
  def expire(_p, _scope), do: {:ok, %{expired: 0, expiry_pending: false}}
end
