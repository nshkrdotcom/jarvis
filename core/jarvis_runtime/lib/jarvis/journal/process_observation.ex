defmodule Jarvis.Journal.ProcessObservation do
  @moduledoc "Authorized process timeline labels; Windows exit correlation is explicitly inferred."
  import Jarvis.Journal.SQL
  alias Jarvis.Journal.Evidence

  @window_us 2_000_000

  def describe(p, scope, grants, id, source, resource, time, cut) do
    case fields(p, scope, grants, id, time) do
      %{fields: f} = entry ->
        result =
          case f do
            %{"platform" => "windows", "operation" => "terminate"} ->
              windows_exit(p, scope, grants, source, resource, cut, entry)

            %{"exit_code" => code} ->
              %{exit_code: code, exit_basis: :native}

            %{"signal" => signal} ->
              %{signal: signal, exit_basis: :native}

            _ ->
              %{}
          end

        Map.merge(
          %{
            executable: f["executable"],
            operation: f["operation"],
            platform: f["platform"],
            directory: f["directory"]
          },
          result
        )

      _ ->
        nil
    end
  end

  defp windows_exit(
         p,
         scope,
         grants,
         source,
         resource,
         cut,
         %{id: id, time: time, fields: f} = termination
       ) do
    executions = query(p.db, "process_execution", [scope, resource, source, cut])

    candidates =
      query(p.db, "process_exit_candidates", [
        scope,
        source,
        cut,
        max(0, time - @window_us),
        min(9_223_372_036_854_775_807, time + @window_us),
        f["pid"],
        f["image"],
        f["session"]
      ])

    with [[start_id, start_time], [^id, ^time]] <- executions,
         %{fields: %{"operation" => "start"}} = start <-
           fields(p, scope, grants, start_id, start_time),
         true <- length(candidates) <= 32,
         records <-
           Enum.map(candidates, fn [candidate, at] -> fields(p, scope, grants, candidate, at) end),
         true <- Enum.all?(records, &is_map/1),
         {:ok, audit} <- correlate(start, termination, records) do
      %{
        exit_code: audit.fields["exit_code"],
        exit_basis: :correlated_audit,
        exit_evidence: audit.id
      }
    else
      _ -> %{exit_basis: :unknown}
    end
  end

  # Never attach an audit status on PID alone. Reject competing starts/exits,
  # missing evidence, mismatched lifetime/image/session and ambiguous matches.
  def correlate(start, termination, records) do
    sf = start.fields
    tf = termination.fields

    matches = fn r ->
      Enum.all?(~w(pid image session platform), &(r.fields[&1] == tf[&1]))
    end

    nearby = Enum.filter(records, matches)
    audits = Enum.filter(nearby, &(&1.fields["operation"] == "exit_status"))
    ends = Enum.filter(nearby, &(&1.fields["operation"] == "terminate"))
    starts = Enum.filter(nearby, &(&1.fields["operation"] == "start" and &1.id != start.id))

    with true <-
           sf["operation"] == "start" and tf["operation"] == "terminate" and
             tf["platform"] == "windows",
         true <-
           matches.(start) and sf["execution"] == tf["execution"] and
             start.time <= termination.time,
         [%{id: ending}] <- ends,
         true <- ending == termination.id and starts == [],
         [audit] <- audits,
         true <-
           audit.time >= start.time and abs(audit.time - termination.time) <= @window_us and
             is_integer(audit.fields["exit_code"]) do
      {:ok, audit}
    else
      _ -> :unknown
    end
  end

  defp fields(p, scope, grants, id, time) do
    if Evidence.visible?(p, scope, id, grants) do
      with %{bytes: bytes} <- Evidence.verified_part(p.db, scope, id, "fields"),
           {:ok, f} when is_map(f) <- JSON.decode(bytes) do
        %{id: id, time: time, fields: f}
      else
        _ -> fail(:integrity)
      end
    end
  end
end
