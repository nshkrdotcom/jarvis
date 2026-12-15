defmodule Jarvis.Diagnostics do
  @moduledoc """
  Optional host-owned, bounded, in-VM operational trace. No evidence, model
  payloads, process messages, paths, configuration or exception text. The
  runtime works without this process. A trace is diagnostic, never authority.
  """
  use GenServer, restart: :temporary
  require Logger

  @capacity 1024
  @context {__MODULE__, :context}
  @events ~w(profile_gate journal_admission discovery_progress work_attempt source_failure runtime_started runtime_start_phase runtime_start_failed runtime_stopped store_save store_failure store_history
    checkout_authority checkout_connection checkout_position checkout_started checkout_finished
    checkout_cancelled checkout_admission history_chain history_tip history_policy history_page
    git_command interpretation_queued interpretation_started interpretation_finished interpretation_admission
    inference_finished citation_validation worker_started worker_finished worker_exception worker_failed history_reconciled report_failed activity_lab)a
  @ids ~w(project trace generation context anchor commit parent frontier head first_commit first_parent
    last_commit base route resource worker_id run recording packet)a
  @numbers ~w(duration_ms timeout_ms elapsed_ms sequence count bytes offset examined included withheld
    remaining paths revision previous_revision attempts queue_depth active_count project_count
    first_seq end_seq next_seq fresh_count reused_count gap_count retired_count
    wanted scanned collecting expired lifecycle eligible sealed unit cutoff task_revisions
    chain_count exit_code missing_count evidence_count excluded citation_count min_citation_count unknown_ref_count
    duplicate_ref_count required_ref_mask returned_ref_mask missing_ref_mask allowed_group_count
    work_count interpretation_count rows_written rows_deleted format_version previous_format reference_count
    context_ceiling context_tokens schema_bytes required_tokens http_status prompt_tokens completion_tokens
    selected_count matched_count cold_work_count cold_interpretation_count archived_count promoted_count first_page last_page synthetic_first synthetic_last scenario_version seed drift_us view_revision queue_wait_ms model_ms epoch first_us last_us queue_ms rendered_revision subscribers attempt)a
  @codes ~w(component operation stage status kind purpose check exception citation_shape comparison_check finish)a
  @status_codes ~w(running accepted failed cancelled interrupted superseded interpret_work summarize_history
    interpret_episode interpret_resource interpret_scan interpret_intent)
  @bools ~w(paused configured complete partial authority retained group_allowed citation_ordered citation_retry
    comparison_required comparison_present comparison_valid normalized)a

  @recorder {__MODULE__, :recorder}

  def start_link(opts \\ []) do
    case Keyword.get(opts, :name, __MODULE__) do
      nil -> GenServer.start_link(__MODULE__, [])
      __MODULE__ -> GenServer.start_link(__MODULE__, [:named_table], name: __MODULE__)
    end
  end

  @doc "Bind this process to an instance's diagnostic ring. Pass the same handle to its workers."
  def attach(owner) when is_pid(owner) do
    table = GenServer.call(owner, :table)
    Process.put(@recorder, table)
    :ok
  end

  defp recorder, do: Process.get(@recorder) || :ets.whereis(__MODULE__)

  @impl true
  def handle_call(:table, _from, table), do: {:reply, table, table}

  @impl true
  def init(options) do
    table =
      :ets.new(
        __MODULE__,
        options ++
          [
            :public,
            :set,
            read_concurrency: true,
            write_concurrency: true
          ]
      )

    :ets.insert(table, {:sequence, 0})
    :ets.insert(table, {:boot, trace_id(), System.system_time(:millisecond)})
    :ets.insert(table, Enum.map(0..(@capacity - 1), &{&1, 0, nil}))
    {:ok, table}
  end

  @doc "Strip private server state and message data from OTP diagnostics without adding status keys."
  def redact_status(status) do
    Map.new(status, fn
      {:log, _} -> {:log, []}
      {key, _} when key in [:state, :message, :reason] -> {key, :redacted}
      pair -> pair
    end)
  end

  def trace_id, do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

  @doc "Scope correlation metadata to one process; explicitly propagate it to spawned tasks."
  def with_context(fields, fun) when is_map(fields) and is_function(fun, 0) do
    old = Process.get(@context)
    Process.put(@context, Map.merge(old || %{}, fields))

    try do
      fun.()
    after
      if is_nil(old), do: Process.delete(@context), else: Process.put(@context, old)
    end
  end

  @doc "Record only allowlisted event fields. Does not send messages or call a server."
  def emit(event, fields \\ %{})

  def emit(event, fields) when event in @events and is_map(fields) do
    case recorder() do
      :undefined ->
        :ok

      table ->
        safe = sanitize(Map.merge(Process.get(@context, %{}), fields))
        seq = :ets.update_counter(table, :sequence, {2, 1})

        row =
          Map.merge(safe, %{
            "event" => Atom.to_string(event),
            "seq" => seq,
            "utc_ms" => System.system_time(:millisecond),
            "mono_ms" => System.monotonic_time(:millisecond),
            "pid" => pid(self())
          })

        slot = rem(seq - 1, @capacity)
        # Atomic conditional replacement prevents a delayed writer from
        # overwriting a newer event in the same ring slot.
        :ets.select_replace(table, [
          {{slot, :"$1", :_}, [{:<, :"$1", seq}], [{{slot, seq, {:const, row}}}]}
        ])

        # Critical failures also survive an early supervisor-start failure in
        # the host's existing stderr/stdout logs. Routine events stay bounded.
        log_critical(event, table, row)

        :ok
    end
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  def emit(_, _), do: :ok

  @doc "Sanitize exception class and code locations; never inspect the exception or frame arguments."
  def exception(event, exception, stacktrace, fields \\ %{}) do
    class = if is_struct(exception), do: exception.__struct__, else: :caught

    frames =
      stacktrace
      |> Enum.take(4)
      |> Enum.flat_map(fn
        {module, function, arity, location}
        when is_atom(module) and is_atom(function) and is_list(location) ->
          [
            %{
              "module" => module,
              "function" => function,
              "arity" => if(is_integer(arity), do: arity, else: nil),
              "line" => integer(location[:line])
            }
          ]

        _ ->
          []
      end)

    emit(event, Map.merge(fields, %{exception: class, frames: frames}))
  rescue
    _ -> :ok
  end

  @doc "Outcome metadata only, with no successful result or error payload retained."
  def outcome(:ok), do: %{status: :ok}
  def outcome({:ok, _}), do: %{status: :ok}
  def outcome({:error, reason}), do: %{status: :error, reason: reason}
  def outcome(_), do: %{status: :unexpected_result}

  @doc "Read a bounded snapshot with explicit boot, sequence and overwrite accounting."
  def snapshot(limit \\ 256) when is_integer(limit) do
    limit = min(@capacity, max(1, limit))

    case recorder() do
      :undefined ->
        %{"available" => false, "reason" => "trace_not_started"}

      table ->
        [{:boot, boot, started}] = :ets.lookup(table, :boot)
        [{:sequence, high}] = :ets.lookup(table, :sequence)
        lower = max(0, high - limit)

        rows =
          :ets.tab2list(table)
          |> Enum.flat_map(fn
            {slot, seq, row} when is_integer(slot) and seq > lower and seq <= high -> [row]
            _ -> []
          end)
          |> Enum.sort_by(& &1["seq"])

        %{
          "available" => true,
          "schema" => 1,
          "boot_id" => boot,
          "started_at_ms" => started,
          "captured_at_ms" => System.system_time(:millisecond),
          "capacity" => @capacity,
          "last_seq" => high,
          "overwritten" => max(0, high - @capacity),
          "omitted_by_limit" => max(0, min(high, @capacity) - limit),
          "snapshot_gaps" => max(0, min(high, limit) - length(rows)),
          "events" => rows,
          "beam" => beam()
        }
    end
  rescue
    _ -> %{"available" => false, "reason" => "trace_snapshot_unavailable"}
  catch
    _, _ -> %{"available" => false, "reason" => "trace_snapshot_unavailable"}
  end

  @doc "Bounded BEAM process health; deliberately excludes state, messages and dictionary."
  def process_health(name) when is_atom(name) and not is_nil(name),
    do: process_health(Process.whereis(name))

  def process_health(pid) when is_pid(pid) or is_nil(pid) do
    case pid do
      nil ->
        %{"alive" => false}

      process ->
        case Process.info(process, [:status, :message_queue_len, :memory, :reductions]) do
          nil ->
            %{"alive" => false}

          info ->
            health_fields(info)
            |> Map.merge(%{"alive" => true, "pid" => pid(process)})
        end
    end
  rescue
    _ -> %{"alive" => false}
  end

  defp beam do
    %{
      "otp_release" => List.to_string(:erlang.system_info(:otp_release)),
      "elixir_version" => System.version(),
      "schedulers_online" => :erlang.system_info(:schedulers_online),
      "process_count" => :erlang.system_info(:process_count),
      "port_count" => :erlang.system_info(:port_count),
      "run_queue" => :erlang.statistics(:run_queue),
      "memory_bytes" => :erlang.memory(:total)
    }
  rescue
    _ -> %{"available" => false}
  end

  defp sanitize(fields) do
    ids =
      for key <- @ids,
          value = fields[key],
          not is_nil(value),
          id = identity(value),
          not is_nil(id),
          into: %{},
          do: {Atom.to_string(key), id}

    numbers =
      for key <- @numbers,
          value = integer(fields[key]),
          not is_nil(value),
          into: %{},
          do: {Atom.to_string(key), value}

    codes =
      for key <- @codes,
          value = code(fields[key]),
          not is_nil(value),
          into: %{},
          do: {Atom.to_string(key), value}

    bools =
      for key <- @bools,
          is_boolean(fields[key]),
          into: %{},
          do: {Atom.to_string(key), fields[key]}

    result = ids |> Map.merge(numbers) |> Map.merge(codes) |> Map.merge(bools)

    result =
      if Map.has_key?(fields, :reason),
        do: Map.put(result, "reason", reason(fields.reason, 0)),
        else: result

    result =
      if Map.has_key?(fields, :retry_reason),
        do: Map.put(result, "retry_reason", reason(fields.retry_reason, 0)),
        else: result

    # Frames are revalidated even when emit/2 is called directly.
    case fields[:frames] do
      frames when is_list(frames) ->
        Map.put(result, "frames", Enum.take(frames, 4) |> Enum.flat_map(&safe_frame/1))

      _ ->
        result
    end
  end

  defp safe_frame(%{"module" => m, "function" => f, "arity" => a, "line" => l}) do
    if is_atom(m) and is_atom(f),
      do: [
        %{"module" => code(m), "function" => code(f), "arity" => integer(a), "line" => integer(l)}
      ],
      else: []
  end

  defp safe_frame(_), do: []

  defp identity(value) when is_binary(value) and byte_size(value) <= 256 do
    if Regex.match?(~r/\A(?:[0-9a-f]{32}|[0-9a-f]{40}|[0-9a-f]{64})\z/, value),
      do: value,
      else: Base.encode16(:crypto.hash(:sha256, value), case: :lower)
  end

  defp identity(_), do: nil

  defp integer(value)
       when is_integer(value) and value >= 0 and value <= 9_223_372_036_854_775_807, do: value

  defp integer(_), do: nil
  defp code(nil), do: nil

  defp code(value) when is_atom(value) do
    name = Atom.to_string(value)

    if byte_size(name) <= 96 and Regex.match?(~r/\A[A-Za-z0-9_!.?]+\z/, name),
      do: name,
      else: "unclassified"
  end

  defp code(value) when value in @status_codes, do: value
  defp code(_), do: nil
  defp reason(_, depth) when depth >= 3, do: "unclassified"

  defp reason({family, stage, cause}, depth) when family in [:history_stage, :work_discovery],
    do: %{"category" => code(family), "stage" => code(stage), "cause" => reason(cause, depth + 1)}

  defp reason({:exit_status, value}, _),
    do: %{"category" => "exit_status", "code" => integer(value)}

  defp reason({:work_acquisition_exception, module}, _),
    do: %{"category" => "work_acquisition_exception", "exception" => code(module)}

  defp reason({:diff_and_read_failed, diff, read}, depth),
    do: %{
      "category" => "diff_and_read_failed",
      "diff" => reason(diff, depth + 1),
      "read" => reason(read, depth + 1)
    }

  defp reason({category, cause}, depth) when category in [:git_status, :work_discovery],
    do: %{"category" => code(category), "cause" => reason(cause, depth + 1)}

  defp reason({:resource_errors, counts}, depth) when is_map(counts),
    do: %{
      "category" => "resource_errors",
      "counts" =>
        Enum.take(counts, 8)
        |> Enum.map(fn {cause, count} ->
          %{"cause" => reason(cause, depth + 1), "count" => integer(count)}
        end)
    }

  defp reason(value, _) when is_struct(value), do: %{"exception" => code(value.__struct__)}

  defp reason(value, _)
       when value in ~w(invalid_interpretation_shape invalid_interpretation_json invalid_interpretation
    invalid_completion unexpected_tool_calls inference_failed interpretation_provider_error worker_failed deadline_elapsed
    worker_unavailable interrupted invalid_evidence_reference invalid_interpretation_evidence invalid_interpretation_anchor invalid_interpretation_reference
    invalid_interpretation_text invalid_interpretation_comparison output_limit),
       do: value

  defp reason(nil, _), do: nil
  defp reason(value, _) when is_atom(value), do: code(value)
  defp reason(_, _), do: "unclassified"
  defp pid(process), do: :erlang.pid_to_list(process) |> List.to_string()

  defp log_critical(event, table, row) do
    if event in [:runtime_start_failed, :store_failure, :worker_exception] do
      [{:boot, boot, _}] = :ets.lookup(table, :boot)
      Logger.warning(fn -> "jarvis_trace " <> JSON.encode!(Map.put(row, "boot_id", boot)) end)
    end
  end

  defp health_fields(info) do
    Map.new(info, fn {k, v} ->
      {Atom.to_string(k), if(is_atom(v), do: Atom.to_string(v), else: v)}
    end)
  end
end
