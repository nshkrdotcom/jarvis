defmodule Jarvis.Journal.Recovery do
  @moduledoc "Stopped-store snapshot and forward-only restore reconciliation."
  import Jarvis.Journal.SQL
  alias Jarvis.Journal.Restriction

  def state(p) do
    snapshot(p.db, fn ->
      %{cut: cut} = Jarvis.Journal.Evidence.stopped_basis!(p)
      if query(p.db, "unknown_attempts", []) != [[0]], do: fail(:uncertain_execution)

      %{
        cut: cut,
        counts: query(p.db, "backup_counts", []),
        streams: query(p.db, "backup_streams", []),
        banks: query(p.db, "backup_banks", []),
        markers: query(p.db, "backup_tombstones", [])
      }
    end)
  end

  # The active store is readable and exclusively stopped. Preserve its proven
  # forward frontiers and ordinary-expiry markers; never guess a missing cut.
  # All changes occur in an unpublished copy of the authenticated backup.
  def restore(p, current, next_store, floor) when is_integer(floor) and floor >= 0 do
    transaction(p.db, fn ->
      if query(p.db, "unknown_attempts", []) != [[0]], do: fail(:uncertain_execution)
      old = query(p.db, "backup_streams", [])

      if length(current.markers) > 100_000, do: fail(:restore_boundary)

      plan =
        case frontier_plan(old, current.streams) do
          {:ok, rows} -> rows
          {:error, reason} -> fail(reason)
        end

      write(p.db, "restore_identity", [
        next_store,
        p.profile,
        p.store,
        p.guard,
        p.revision,
        p.digest
      ])

      query(p.db, "restore_ordinal_seed", [current.cut])
      query(p.db, "restore_ordinal", [current.cut])

      restore_frontiers(plan, next_store, p.db)

      for marker <- current.markers, do: query(p.db, "restore_marker", marker)
      query(p.db, "boot_attempts", [System.system_time(:microsecond)])
      query(p.db, "boot_active", [])
      query(p.db, "restore_pending_work", [])
      query(p.db, "restore_withdraw_banks", [])

      for [scope, id, engine, fingerprint, partition, cut] <- current.banks,
          do: query(p.db, "restore_bank", [scope, id, engine, fingerprint, partition, cut, scope])

      withdraw_marked(p.db, 0)
      withdraw_opaque(p.db, 0)
      for [scope] <- query(p.db, "restore_scopes", []), do: expire(p.db, scope, floor, 0)
      :restored
    end)
  end

  defp withdraw_marked(db, count) when count <= 100_000 do
    case query(db, "restore_marker_victims", []) do
      [] ->
        :ok

      rows ->
        for [scope, id, reason] <- rows do
          withdraw_existing(db, scope, id, reason)
        end

        withdraw_marked(db, count + length(rows))
    end
  end

  defp withdraw_marked(_, _), do: fail(:maintenance_required)

  defp withdraw_opaque(db, count) when count <= 4096 do
    case query(db, "restore_opaque_consumers", []) do
      [] ->
        :ok

      rows ->
        withdraw_rows(rows, db)

        withdraw_opaque(db, count + length(rows))
    end
  end

  defp withdraw_opaque(_, _), do: fail(:maintenance_required)

  defp expire(db, scope, floor, count) when count <= 100_000 do
    case query(db, "retention_due", [scope, floor]) do
      [] ->
        :ok

      rows ->
        Restriction.withdraw(db, scope, Enum.map(rows, &hd/1), :expired)
        expire(db, scope, floor, count + length(rows))
    end
  end

  defp expire(_, _, _, _), do: fail(:maintenance_required)

  @doc "Report exact lost positions, including gaps with no artifact ordinal."
  def losses(saved, current) do
    with {:ok, plan} <- frontier_plan(saved, current) do
      {:ok, for(%{loss: loss} <- plan, loss != nil, do: loss)}
    end
  end

  # Both inputs are ordered by the same composite stream identity. Do not
  # accept an unmatched suffix or a divergent checkpoint at an equal offset.
  defp frontier_plan(saved, current) when length(saved) == length(current) do
    plan = Enum.zip_with(saved, current, &frontier/2)
    if :invalid in plan, do: {:error, :restore_boundary}, else: {:ok, plan}
  end

  defp frontier_plan(_, _), do: {:error, :restore_boundary}

  defp frontier(
         [scope, source, stream, old_gen, first, prior_checkpoint, old_retired],
         [scope, source, stream, generation, next, checkpoint, retired]
       )
       when retired >= old_retired and
              (next > first or (next == first and checkpoint == prior_checkpoint)) do
    loss =
      if next > first do
        %{scope: scope, source: source, stream: stream, first: first, last: next - 1}
      end

    %{
      loss: loss,
      key: [scope, source, stream],
      first: first,
      next: next,
      generation: max(generation, old_gen) + 1,
      checkpoint: checkpoint,
      retired: old_retired
    }
  end

  defp frontier(_, _), do: :invalid

  defp restore_frontiers(plan, next_store, db) do
    for row <- plan do
      if row.loss do
        identity = [next_store | row.key] ++ [row.first, row.next]
        digest = :crypto.hash(:sha256, :erlang.term_to_binary(identity))
        write(db, "receipt", row.key ++ [row.first, row.loss.last, digest, nil, "gap"])
        detail = JSON.encode!(%{"count" => row.next - row.first})
        write(db, "gap", row.key ++ [row.first, nil, nil, "restore_loss", detail])
      end

      args = [row.generation, row.next, row.checkpoint, row.retired]
      write(db, "restore_frontier", args ++ row.key ++ [row.first])
    end
  end

  defp withdraw_existing(db, scope, id, reason) do
    if query(db, "artifact_ord", [scope, id]) != [],
      do:
        Restriction.withdraw(
          db,
          scope,
          [id],
          if(reason == "forgotten", do: :forgotten, else: :expired)
        )
  end

  defp withdraw_rows(rows, db) do
    for [scope, id] <- rows do
      if query(db, "artifact_ord", [scope, id]) != [],
        do: Restriction.withdraw(db, scope, [id], :expired)
    end
  end
end
