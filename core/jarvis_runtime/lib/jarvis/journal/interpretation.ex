defmodule Jarvis.Journal.Interpretation do
  @moduledoc "Freeze exact interpretation inputs and conditionally accept a settled attempt."
  import Jarvis.Journal.SQL
  import Jarvis.Journal.Evidence
  alias Jarvis.Core.{WorkingContext, CognitiveProposal, EvidencePassage}
  alias Jarvis.Cognition.Route
  alias Jarvis.Journal.Tasks
  # A fresh work key includes the actual route and exact immutable manifest.
  # Call only when a physical model slot is available; never enqueue payloads.
  def recover_attempts(p, scope, recorded) do
    transaction(p.db, fn ->
      fence!(p, scope)
      query(p.db, "recover_scope_attempts", [recorded, scope])
      query(p.db, "recover_scope_active", [scope])
      :ok
    end)
  end

  def pending_units(p, scope) do
    snapshot(p.db, fn ->
      fence!(p, scope)
      query(p.db, "pending_units", [scope]) |> List.flatten()
    end)
  end

  def prepare(p, scope, grants, recorded, requested) when is_integer(requested) do
    p = Jarvis.Journal.Retention.sample(p, scope)

    Jarvis.Journal.Budget.routine(p, fn ->
      fence!(p, scope)

      with [[unit, cutoff, manifest]] <- query(p.db, "pending_unit", [scope, requested]),
           %{bytes: bytes} <- verified_part(p.db, scope, manifest, "body"),
           {:ok, %{"original" => primary, "primary" => primary_ids} = measured} <-
             JSON.decode(bytes),
           true <- is_list(primary_ids) and length(primary_ids) in 1..8,
           true <-
             Enum.map(query(p.db, "unit_member_rows", [scope, unit]), &Enum.at(&1, 1)) ==
               primary_ids,
           [row] <- query(p.db, "original_info", [scope, primary]),
           {_, %{interpret: %{route: route}}} <- descriptor(p, scope, row, grants, "interpret"),
           :ok <- Route.validate(route),
           true <- route.mode in [:local, :test] and route.structured? do
        ids =
          [
            primary
            | Enum.map(
                query(p.db, "lineage_originals", [scope, manifest, scope, scope]),
                &Enum.at(&1, 1)
              )
          ]
          |> Enum.uniq()

        candidates = Tasks.candidates(p, scope, row, grants, route)
        ids = Enum.uniq(primary_ids ++ Enum.map(candidates, & &1.original) ++ ids)
        entries = Enum.flat_map(ids, &packet_entry(p, scope, &1, grants, route))

        packet =
          WorkingContext.packet(manifest, entries)
          |> WorkingContext.with_tasks(primary_ids, candidates)
          |> WorkingContext.with_measurements(measured)

        packet =
          update_in(packet.model["coverage"]["omitted"], &(&1 + length(ids) - length(entries)))

        prepare_attempt(p, scope, {unit, cutoff, manifest}, packet, route, recorded, primary_ids)
      else
        _ -> :idle
      end
    end)
  end

  defp packet_entry(p, scope, id, grants, route) do
    with [[ord, ^id, kind, _, rep, time, _, _] = row] <- query(p.db, "original_info", [scope, id]),
         {_, %{interpret: %{route: ^route}}} <- descriptor(p, scope, row, grants, "interpret"),
         {key, %{bytes: bytes, fidelity: fidelity}} <- first_text_part(p.db, scope, id),
         true <- String.valid?(bytes) and byte_size(bytes) > 0 do
      %{bytes: excerpt, extent: extent} = EvidencePassage.prefix(bytes, 1600)

      [
        %{
          id: id,
          ord: ord,
          kind: kind,
          representation: rep,
          occurred_us: time,
          key: key,
          bytes: excerpt,
          extent: extent,
          full_bytes: byte_size(bytes),
          fidelity: fidelity,
          fields:
            if(key == "fields" and byte_size(excerpt) == byte_size(bytes),
              do: decoded_fields(bytes),
              else: %{}
            )
        }
      ]
    else
      _ -> []
    end
  end

  defp decoded_fields(bytes) do
    case JSON.decode(bytes) do
      {:ok, fields} when is_map(fields) -> fields
      _ -> %{}
    end
  end

  defp first_text_part(db, scope, id) do
    Enum.find_value(["text", "fields"], fn key ->
      case verified_part(db, scope, id, key) do
        %{fidelity: fidelity} = part when fidelity in ["source_text", "structured"] -> {key, part}
        _ -> nil
      end
    end)
  end

  # Issue is fenced; returned/uncertain are settlement metadata and may be
  # recorded after local revocation. They contain no provider response content.
  def provider_phase(p, job, :issued) do
    Jarvis.Journal.Budget.routine(p, fn ->
      fence!(p, job.scope)
      write(p.db, "issue_attempt", [job.scope, job.work, job.attempt])
      Jarvis.ModelExecution.issue!(p.db, job.attempt, job.fingerprint)
    end)
  end

  def provider_phase(p, job, :returned) do
    transaction(p.db, fn ->
      Jarvis.ModelExecution.return!(p.db, job.attempt, job.fingerprint)
      # A concurrent restriction may already have withdrawn the content.
      query(p.db, "provider_returned", [job.scope, job.work, job.attempt])
      :ok
    end)
  end

  def provider_phase(p, job, :uncertain) do
    transaction(p.db, fn ->
      write(p.db, "provider_uncertain", [
        System.system_time(:microsecond),
        job.scope,
        job.work,
        job.attempt
      ])
    end)
  end

  def settle(p, grants, job, result, recorded) do
    p = Jarvis.Journal.Retention.sample(p, job.scope)

    Jarvis.Journal.Budget.routine(p, fn ->
      scope = job.scope
      fence!(p, scope)
      epoch = scope_descriptor!(p, scope).scope_epoch

      case query(p.db, "settle_fence", [
             scope,
             job.work,
             job.attempt,
             p.store,
             p.gate_epoch,
             epoch,
             p.revision
           ]) do
        [[manifest, unit, cutoff]] when manifest == job.manifest and cutoff == job.cutoff ->
          checked = validate_attempt(p, job, grants, result)

          finish_attempt(
            checked,
            p,
            Map.put(job, :rule, match?({:deterministic, _}, result)),
            unit,
            recorded
          )

        _ ->
          fail(:stale_authority)
      end
    end)
    |> case do
      {:ok, {:accepted, revisions}} ->
        Jarvis.Diagnostics.emit(:interpretation_finished, %{
          component: :journal,
          status: :accepted,
          retained: true,
          trace: job.attempt,
          worker_id: job.work,
          cutoff: job.cutoff,
          task_revisions: revisions
        })

        {:ok, :accepted}

      {:ok, :unavailable} = outcome ->
        Jarvis.Diagnostics.emit(:interpretation_finished, %{
          component: :journal,
          status: :unavailable,
          retained: false,
          trace: job.attempt,
          worker_id: job.work,
          cutoff: job.cutoff
        })

        outcome

      other ->
        other
    end
  end

  defp prepare_target(p, scope, work, packet, recorded, inputs, manifest) do
    case query(p.db, "work_target", [scope, work]) do
      [[nil]] ->
        originals = Enum.map(packet.refs, fn {_, e} -> e.id end)
        candidate_inputs = Enum.flat_map(packet.candidates, fn {_, c} -> c.inputs end)

        target =
          derived(p.db, scope, "context.packet", "derived", nil, recorded, inputs, [
            manifest | originals ++ candidate_inputs
          ])

        write(p.db, "bind_work_target", [target, scope, work])
        target

      [[target]] ->
        %{bytes: bytes} = verified_part(p.db, scope, target, "body")
        unless JSON.decode!(bytes) == inputs, do: fail(:integrity)
        target
    end
  end

  defp settle_members(p, scope, unit, job) do
    for [_, original, "pending"] <- query(p.db, "unit_member_rows", [scope, unit]) do
      status =
        case primary_status(job, original) do
          nil -> "unavailable"
          e -> input_coverage(e)
        end

      write(p.db, "unit_member_state", [status, scope, unit, original])
      status
    end
  end

  defp mark_primary_inputs(primary_ids, p, scope, unit) do
    for id <- primary_ids,
        do: write(p.db, "unit_member_state", ["unavailable", scope, unit, id])
  end

  defp packet_current?(job, p, scope, grants) do
    Enum.all?(job.packet.refs, fn {_, entry} ->
      case packet_entry(p, scope, entry.id, grants, job.route) do
        [^entry] -> true
        _ -> false
      end
    end)
  end

  defp primary_status(job, original) do
    Enum.find_value(job.packet.primary_refs, fn ref ->
      e = job.packet.refs[ref]
      if e.id == original, do: e
    end)
  end

  defp unit_status(states) do
    if states != [] and Enum.all?(states, &(&1 == "processed")),
      do: "processed",
      else: "partial"
  end

  defp input_coverage(e) do
    if byte_size(e.bytes) == e.full_bytes, do: "processed", else: "partial"
  end

  defp prepare_attempt(p, scope, {unit, cutoff, manifest}, packet, route, recorded, primary_ids) do
    if packet.primary_refs == [] do
      mark_primary_inputs(primary_ids, p, scope, unit)

      write(p.db, "settle_unit", ["unavailable", "no_text_extent", nil, scope, unit])
      :idle
    else
      epoch = scope_descriptor!(p, scope).scope_epoch
      fingerprint = route_fingerprint(route)
      inputs = WorkingContext.input_manifest(packet, fingerprint, cutoff)
      key = digest(["interpret", 2, p.store, scope, epoch, p.revision, inputs])

      [[work]] =
        query(p.db, "prepare_work", [
          scope,
          id(),
          key,
          p.store,
          p.gate_epoch,
          epoch,
          p.revision,
          manifest
        ])

      frozen =
        prepare_target(p, scope, work, packet, recorded, inputs, manifest)

      attempt = id()
      write(p.db, "start_attempt", [scope, attempt, work, recorded])
      write(p.db, "active_attempt", [scope, work, attempt])

      %{
        scope: scope,
        work: work,
        attempt: attempt,
        cutoff: cutoff,
        manifest: manifest,
        packet: packet,
        route: route,
        fingerprint: fingerprint,
        frozen: frozen
      }
    end
  end

  defp validate_attempt(p, job, grants, {:deterministic, proposal}) do
    with {:rule, ^proposal} <- Jarvis.Core.ContinuousWork.plan(job.packet) do
      check_packet(p, job, grants, {:ok, proposal}, "attempt_prepared")
    else
      _ -> {:error, :invalid_rule}
    end
  end

  defp validate_attempt(p, job, grants, result),
    do: check_packet(p, job, grants, result, "attempt_returned")

  defp check_packet(p, job, grants, result, proof) do
    scope = job.scope
    cutoff = job.cutoff

    with {:ok, proposal} <- result,
         [[1]] <- query(p.db, proof, [scope, job.work, job.attempt]),
         true <- route_fingerprint(job.route) == job.fingerprint,
         [[target]] <- query(p.db, "work_target", [scope, job.work]),
         true <- target == job.frozen,
         %{bytes: frozen_bytes} <- verified_part(p.db, scope, target, "body"),
         true <-
           JSON.decode!(frozen_bytes) ==
             WorkingContext.input_manifest(job.packet, job.fingerprint, cutoff),
         true <- Tasks.candidates_current?(p, scope, job.packet, grants, job.route),
         true <-
           packet_current?(job, p, scope, grants),
         do: CognitiveProposal.validate(proposal, job.packet)
  end

  defp finish_attempt(checked, p, job, unit, recorded) do
    %{scope: scope, manifest: manifest, cutoff: cutoff} = job

    case checked do
      {:ok, accepted} ->
        body =
          Map.merge(accepted, %{
            "route_fingerprint" => job.fingerprint,
            "manifest" => manifest,
            "cutoff" => cutoff,
            "schema" => 1,
            "request_digest" => digest(job.packet.model),
            "coverage" => job.packet.model["coverage"],
            "references" =>
              Map.new(job.packet.refs, fn {ref, e} ->
                {ref, %{"original" => e.id, "part" => e.key, "extent" => e.extent}}
              end)
          })

        originals = job.packet.refs |> Map.values() |> Enum.map(& &1.id) |> Enum.uniq()
        candidate_inputs = Enum.flat_map(job.packet.candidates, fn {_, c} -> c.inputs end)

        time =
          job.packet.primary_refs
          |> Enum.map(&job.packet.refs[&1].occurred_us)
          |> Enum.filter(&is_integer/1)
          |> Enum.max(fn -> nil end)

        result_id =
          derived(p.db, scope, "context.interpreted", "inferred", time, recorded, body, [
            job.frozen,
            manifest | originals ++ candidate_inputs
          ])

        for category <- ~w(changes links alternatives questions),
            {claim, i} <- Enum.with_index(accepted[category]),
            ref <- claim["refs"] do
          e = job.packet.refs[ref]

          write(p.db, "support_edge", [
            scope,
            result_id,
            "#{category}:#{i}",
            e.id,
            e.key,
            hd(e.extent),
            List.last(e.extent)
          ])
        end

        revisions = Tasks.reduce(p.db, scope, result_id, accepted, job.packet, time, recorded)

        states =
          settle_members(p, scope, unit, job)

        state =
          unit_status(states)

        write(p.db, "settle_attempt", [
          if(job.rule, do: "rule_accepted", else: "accepted"),
          recorded,
          scope,
          job.work,
          job.attempt
        ])

        write(p.db, "accept_work", [result_id, scope, job.work])
        write(p.db, "settle_unit", [state, "accepted", result_id, scope, unit])
        query(p.db, "accept_head", [result_id, cutoff, scope, cutoff, cutoff])
        write(p.db, "clear_attempt", [scope, job.work, job.attempt])
        {:accepted, length(revisions)}

      _ ->
        # Invalid/unavailable results do not move the head or claim coverage.
        # Leave replay-safe work pending for a later qualified attempt.
        write(p.db, "settle_attempt", [
          "unavailable",
          recorded,
          scope,
          job.work,
          job.attempt
        ])

        write(p.db, "settle_unit", ["pending", "attempt_failed", nil, scope, unit])
        write(p.db, "clear_attempt", [scope, job.work, job.attempt])
        :unavailable
    end
  end
end
