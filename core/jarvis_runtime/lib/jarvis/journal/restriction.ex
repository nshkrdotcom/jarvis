defmodule Jarvis.Journal.Restriction do
  @moduledoc "Guarded resumable restriction; bounded ordinary expiry. No claim of external erasure."
  import Jarvis.Journal.SQL
  @limit 4096

  def preview(p, scope, original) when is_binary(original) do
    transaction(p.db, fn -> plan(p, scope, original) end)
  end

  defp plan(p, scope, original) do
    [[gate_epoch, scope_epoch]] =
      query(p.db, "restriction_fence", [scope, p.profile, p.store, p.guard])

    origins = query(p.db, "restriction_origins", [scope, original])
    if origins == [] or length(origins) > 64, do: fail(:invalid_target)
    [[roots, affected]] = query(p.db, "restriction_counts", [scope, original])
    if roots == 0, do: fail(:invalid_target)
    [[cut]] = query(p.db, "scope_cut", [scope])
    # Disarmed exclusive maintenance freezes the identity set. The global
    # immutable admission cut, scope fence, exact origin selector and counts
    # bind the preview; no content or unbounded ID list leaves SQLite.
    digest =
      :crypto.hash(
        :sha256,
        :erlang.term_to_binary(
          [
            p.profile,
            p.store,
            p.guard,
            gate_epoch,
            scope_epoch,
            scope,
            original,
            cut,
            origins,
            roots,
            affected
          ],
          [:deterministic]
        )
      )

    %{
      scope: scope,
      original: original,
      originals: roots,
      affected: affected,
      digest: Base.encode16(digest, case: :lower),
      scope_epoch: scope_epoch,
      origins: origins
    }
  end

  # The independent pending guard must already be durable. Materialize its
  # exact dependency closure once. A restart resumes that set, not a new
  # preview of a partially deleted graph. The guard remains pending until the
  # final transaction changes both its token and the command receipt.
  def commit(
        p,
        %{
          "scope" => scope,
          "original" => original,
          "digest" => expected,
          "operation" => operation,
          "next_token" => token
        },
        recorded
      ) do
    args = [
      operation,
      scope,
      :crypto.hash(:sha256, p.guard),
      Base.decode16!(expected, case: :lower),
      token
    ]

    with {:ok, result} <-
           transaction(p.db, fn ->
             prepare_restriction(p, args, scope, original, expected, recorded, operation)
           end) do
      continue(p, args, result, recorded)
    end
  end

  defp continue(p, [operation, scope, _, _, token] = args, result, recorded) do
    step =
      transaction(p.db, fn ->
        [[payload]] = query(p.db, "restriction_pending", args)
        unless JSON.decode!(payload) == result, do: fail(:integrity)

        require_restriction_fence(p, scope, result)

        case query(p.db, "restriction_batch", [operation]) do
          [] ->
            rebuild(p.db, scope)
            write(p.db, "restriction_scope", [scope, result["scope_epoch"]])
            write(p.db, "restriction_token", [token, p.profile, p.store, p.guard])
            receipt = %{originals: result["originals"], affected: result["affected"]}
            write(p.db, "restriction_finish", [JSON.encode!(receipt), recorded, operation])
            {:done, receipt}

          batch ->
            purge_batch(batch, p, scope, operation)

            :more
        end
      end)

    case step do
      {:ok, :more} -> continue(p, args, result, recorded)
      {:ok, {:done, receipt}} -> {:ok, receipt}
      error -> error
    end
  end

  def committed?(p, %{
        "operation" => operation,
        "scope" => scope,
        "next_token" => token,
        "digest" => digest
      }) do
    case transaction(p.db, fn ->
           query(p.db, "restriction_committed", [
             operation,
             scope,
             token,
             Base.decode16!(digest, case: :lower)
           ])
         end) do
      {:ok, [[_]]} -> true
      _ -> false
    end
  end

  def closure(db, scope, originals) do
    affected =
      originals
      |> Enum.flat_map(fn id -> query(db, "closure", [scope, id]) end)
      |> Enum.uniq_by(&hd/1)

    if length(affected) > @limit, do: fail(:maintenance_required)
    Enum.sort_by(affected, &List.last/1, :desc)
  end

  def withdraw(db, scope, originals, reason \\ :forgotten)
      when reason in [:forgotten, :expired] do
    affected = closure(db, scope, originals)
    for [id, source, _] <- affected, do: purge(db, scope, id, source, reason)
    rebuild(db, scope)
    %{originals: length(originals), affected: length(affected)}
  end

  defp purge(db, scope, id, source, reason) do
    # Dependents first, including external publication withdrawal. Access is
    # closed by the host throughout a persistent multi-transaction operation.
    for name <-
          ~w(withdraw_generation withdraw_feed remove_selection remove_owner_target remove_work reset_head reset_interpreted remove_unit_manifest reset_members reset_unit_result task_unclose task_head_recover task_claim_recover remove_task_focus remove_task_edges remove_task_questions clear_task_parent remove_task remove_task_claim) do
      query(db, name, [scope, id])
    end

    if source do
      query(db, if(reason == :expired, do: "mark_expired", else: "mark"), [scope, id])
      for name <- ~w(clear_ack clear_duplicate retire), do: query(db, name, [scope, id])
    end

    query(db, "unindex", [scope, id])
    write(db, "purge", [scope, id])
  end

  defp rebuild(db, scope) do
    query(db, "rediscover", [scope])
    query(db, "restore_measured", [scope])
    query(db, "restore_interpreted", [scope])
  end

  defp block_origins(plan, scope, p) do
    for [binding, domain, lo, hi, occurrence] <- plan.origins do
      block =
        Base.encode16(
          :crypto.hash(
            :sha256,
            :erlang.term_to_binary([binding, domain, lo, hi, occurrence], [
              :deterministic
            ])
          ),
          case: :lower
        )

      args =
        if occurrence,
          do: [scope, binding, block, nil, nil, nil, occurrence],
          else: [scope, binding, block, domain, lo, hi, nil]

      query(p.db, "restriction_block", args)
    end
  end

  defp purge_batch(batch, p, scope, operation) do
    for [id, source, ord] <- batch do
      purge(p.db, scope, id, source, :forgotten)
      write(p.db, "restriction_remove_target", [operation, ord])
    end
  end

  defp prepare_restriction(p, args, scope, original, expected, recorded, operation) do
    case query(p.db, "restriction_pending", args) do
      [[payload]] ->
        JSON.decode!(payload)

      [] ->
        plan = plan(p, scope, original)
        unless plan.digest == expected, do: fail(:stale_preview)

        result = %{
          "originals" => plan.originals,
          "affected" => plan.affected,
          "scope_epoch" => plan.scope_epoch
        }

        write(p.db, "restriction_begin", args ++ [JSON.encode!(result), recorded])
        query(p.db, "restriction_targets", [scope, original, operation])

        unless query(p.db, "restriction_remaining", [operation]) == [[plan.affected]],
          do: fail(:integrity)

        block_origins(plan, scope, p)

        result
    end
  end

  defp require_restriction_fence(p, scope, result) do
    unless Enum.any?(
             query(p.db, "restriction_fence", [scope, p.profile, p.store, p.guard]),
             fn [_, epoch] -> epoch == result["scope_epoch"] end
           ),
           do: fail(:stale_authority)
  end
end
