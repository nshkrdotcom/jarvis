defmodule Jarvis.Journal.Recovery do
  @moduledoc "Stopped-store snapshot and forward-only restore reconciliation."
  import Jarvis.Journal.SQL
  alias Jarvis.Journal.Restriction

  def state(p) do
    snapshot(p.db, fn ->
      [[cut]] = query(p.db, "backup_cut", [])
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

      unless length(old) == length(current.streams) and length(current.markers) <= 100_000,
        do: fail(:restore_boundary)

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

      restore_frontiers(old, current, next_store, p)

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

  defp restore_frontiers(old, current, next_store, p) do
    for {[scope, source, stream, prior_gen, prior_next, _prior_checkpoint, prior_retired],
         [scope2, source2, stream2, generation, next, checkpoint, retired]} <-
          Enum.zip(old, current.streams) do
      unless {scope, source, stream} == {scope2, source2, stream2} and next >= prior_next and
               retired >= prior_retired,
             do: fail(:restore_boundary)

      if next > prior_next do
        digest =
          :crypto.hash(
            :sha256,
            :erlang.term_to_binary([next_store, scope, source, stream, prior_next, next])
          )

        write(p.db, "receipt", [scope, source, stream, prior_next, next - 1, digest, nil, "gap"])

        write(p.db, "gap", [
          scope,
          source,
          stream,
          prior_next,
          nil,
          nil,
          "restore_loss",
          JSON.encode!(%{"count" => next - prior_next})
        ])
      end

      # Never compact accepted backup positions. A missing post-backup range
      # remains a real explicit gap, not a successful replay receipt.
      write(p.db, "restore_frontier", [
        max(generation, prior_gen) + 1,
        next,
        checkpoint,
        prior_retired,
        scope,
        source,
        stream,
        prior_next
      ])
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
