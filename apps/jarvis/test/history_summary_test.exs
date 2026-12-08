defmodule Jarvis.HistorySummaryTest do
  use ExUnit.Case, async: true

  alias Jarvis.Cognition.Route
  alias Jarvis.Core.{Ledger, WorldModel}
  alias Jarvis.Core.WorldModel.{History, Interpretation, Query}
  alias Jarvis.Store.SQLite

  @now 1_700_000_000_000
  @response %{
    "summary" => %{"text" => "Two retained records were observed.", "evidence_refs" => "e1,e2"},
    "hypotheses" => [],
    "questions" => [
      %{"text" => "What remains unresolved?", "evidence_refs" => "e1"}
    ]
  }

  defmodule Reader do
    @behaviour Jarvis.Host.Executor
    @impl true
    def scan(_, _, _), do: {:error, :not_configured}

    @impl true
    def read_resource("work", "doc", 2, _, _),
      do: {:ok, %{"revision" => 2, "text" => "Synthetic excerpt only."}}

    def read_resource(_, _, _, _, _), do: {:error, :unknown_resource}
  end

  defp fixture do
    dir = Path.join(System.tmp_dir!(), "jarvis-wm08-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    clock = start_supervised!({Agent, fn -> @now end})
    read = fn -> Agent.get(clock, & &1) end

    route = %Route{
      id: "mock",
      mode: :test,
      destination: "in-process fixture",
      account: "fixture",
      qualified?: true,
      structured?: true,
      client:
        Inference.Client.new!(
          adapter: Inference.Adapters.Mock,
          model: "fixture",
          adapter_opts: [response_object: @response]
        )
    }

    {clock,
     [
       projects: ["work", "other"],
       clock: read,
       wall_clock: read,
       store: {SQLite, Path.join(dir, "profile.db")},
       executor: {Reader, nil},
       routes: [route],
       test_mode: true
     ]}
  end

  defp advance(clock), do: Agent.update(clock, &(&1 + 1_000))

  defp wait(fun, attempts \\ 300)
  defp wait(_, 0), do: flunk("history summary fixture did not settle")

  defp wait(fun, attempts) do
    case fun.() do
      {:done, value} ->
        value

      :wait ->
        Process.sleep(10)
        wait(fun, attempts - 1)
    end
  end

  defp summary(server, id) do
    wait(fn ->
      case Jarvis.history_summary(server, "work", id) do
        {:ok, %{"status" => "running"}} -> :wait
        {:ok, record} -> {:done, record}
        error -> flunk("unexpected summary result: #{inspect(error)}")
      end
    end)
  end

  defp facts(n) do
    %{"branch" => "main", "staged" => 0, "modified" => n, "untracked" => 0, "conflicted" => 0}
  end

  test "frozen history selection and multi-record citations are bounded and deterministic" do
    ledger = Ledger.new() |> Ledger.enroll("work") |> Ledger.enroll("other")

    ledger =
      Enum.reduce(1..8, ledger, fn n, acc ->
        {:ok, next} = Ledger.scan(acc, "work", facts(n), @now + n)
        next
      end)

    {:ok, ledger} = Ledger.scan(ledger, "other", facts(9), @now + 9)
    assert {:error, :invalid_history_range} = History.summary_context(ledger, "work", @now, @now)

    assert {:error, :insufficient_history_evidence} =
             History.summary_context(ledger, "other", @now, @now + 10)

    assert {:ok, context} = History.summary_context(ledger, "work", @now, @now + 10)
    assert {:ok, ^context} = History.summary_context(ledger, "work", @now, @now + 10)
    assert context["window"]["eligible_at_selection"] == 8
    assert length(context["evidence"]) == 6

    assert Enum.map(context["evidence"], & &1["observed_at_ms"]) ==
             Enum.map(8..3//-1, &(@now + &1))

    assert History.valid_summary_context?(context)
    assert History.valid_summary_context?(JSON.decode!(JSON.encode!(context)))
    refute History.valid_summary_context?(put_in(context, ["window", "from_ms"], @now + 8))
    assert byte_size(JSON.encode!(Interpretation.model_input(context))) <= 6_000

    schema = Interpretation.schema(context)
    refs = get_in(schema, ~w(properties summary properties evidence_refs))
    assert refs["type"] == "string"
    assert length(refs["enum"]) == 31
    assert "e1,e2" in refs["enum"]
    assert "e1,e2,e3,e4,e5,e6" in refs["enum"]
    refute "e2,e3" in refs["enum"]
    question_refs = get_in(schema, ~w(properties questions items properties evidence_refs))
    assert length(question_refs["enum"]) == 63
    assert "e2" in question_refs["enum"]

    for bad <- ["e1", "e2,e3", "e1,e1", "e1,e7", "e2,e1", "e1, e2", ~w(e1 e2)] do
      assert {:error, _} =
               Interpretation.reconcile(
                 context,
                 put_in(@response, ["summary", "evidence_refs"], bad)
               )
    end

    for bad <- ["e7", "e1,e1", "e2,e1", ["e1"], ""] do
      candidate =
        update_in(@response, ["questions"], fn [q] -> [Map.put(q, "evidence_refs", bad)] end)

      assert {:error, :invalid_interpretation_reference} =
               Interpretation.reconcile(context, candidate)
    end

    candidate = put_in(@response, ["summary", "evidence_refs"], "e1,e2,e3,e4,e5,e6")
    assert {:ok, result} = Interpretation.reconcile(context, candidate)
    assert {:ok, resolved} = Query.resolve(context, result["summary"]["evidence_ids"])
    assert resolved == context["evidence"]
  end

  test "explicit local synthesis persists once, remains project-scoped and respects corrections" do
    {clock, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    id =
      try do
        assert {:error, :background_disabled} =
                 Jarvis.request_history_summary(server, "work", @now, @now + 10_000)

        assert {:ok, _} = Jarvis.enroll_resource(server, "work", "doc", "document", "Note", 1)
        advance(clock)
        assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 2)
        advance(clock)
        assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 3)
        assert :ok = Jarvis.configure_background(server, "mock")

        assert {:error, :insufficient_history_evidence} =
                 Jarvis.request_history_summary(server, "other", @now, @now + 10_000)

        assert {:ok, %{"id" => id}} =
                 Jarvis.request_history_summary(server, "work", @now, @now + 10_000)

        assert {:ok, %{"id" => ^id}} =
                 Jarvis.request_history_summary(server, "work", @now, @now + 10_000)

        record = summary(server, id)
        assert record["status"] == "accepted"
        assert record["context"]["purpose"] == "summarize_history"

        assert {:ok, [_, _]} =
                 Query.resolve(record["context"], record["result"]["summary"]["evidence_ids"])

        assert {:error, :unknown_history_summary} = Jarvis.history_summary(server, "other", id)

        assert {:error, :history_summary_cooldown} =
                 Jarvis.request_history_summary(server, "work", @now, @now + 20_000)

        assert {:ok, view} = Jarvis.world_model(server, "work")
        assert view["latest_history_summary"] == record
        assert {:ok, [^record]} = Jarvis.history_summaries(server, "work", limit: 1)
        assert {:ok, []} = Jarvis.history_summaries(server, "other")
        assert [brief] = WorldModel.Context.compile(view)["interpretations"]
        assert brief["window"] == record["context"]["window"]

        assert {:ok, _} =
                 Jarvis.correct_interpretation(server, "work", id, "Only revision reports.")

        assert {:ok, %{"status" => "superseded"}} = Jarvis.history_summary(server, "work", id)
        assert {:ok, view} = Jarvis.world_model(server, "work")
        assert view["latest_history_summary"] == nil
        assert WorldModel.Context.compile(view)["interpretations"] == []
        id
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, %{"status" => "superseded"}} = Jarvis.history_summary(server, "work", id)
      assert :ok = Jarvis.pause(server)

      assert {:error, :paused} =
               Jarvis.request_history_summary(server, "work", @now, @now + 10_000)

      assert :ok = Jarvis.clear_history(server, "work")
      assert {:error, :unknown_history_summary} = Jarvis.history_summary(server, "work", id)
    after
      GenServer.stop(server)
    end
  end

  test "superseding an excerpt removes mixed historical synthesis and its questions" do
    {clock, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, _} = Jarvis.enroll_resource(server, "work", "doc", "document", "Note", 1)
      advance(clock)
      assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 2)
      advance(clock)
      assert {:ok, preview} = Jarvis.prepare_resource_read(server, "work", "doc")

      assert {:ok, %{status: :accepted}} =
               Jarvis.confirm(server, preview.operation_id, preview.digest)

      wait(fn ->
        case Jarvis.job(server, preview.operation_id) do
          {:ok, %{job: %{"status" => "verified"}}} -> {:done, :ok}
          _ -> :wait
        end
      end)

      assert :ok = Jarvis.configure_background(server, "mock")

      assert {:ok, %{"id" => id}} =
               Jarvis.request_history_summary(server, "work", @now, @now + 10_000)

      record = summary(server, id)
      assert record["status"] == "accepted"

      assert Enum.map(record["context"]["evidence"], & &1["kind"]) ==
               ~w(resource_excerpt resource_revision)

      assert {:ok, view} = Jarvis.world_model(server, "work")
      question = Enum.find(view["questions"], &(&1["kind"] == "model_question"))
      assert question["interpretation_id"] == id

      assert {:ok, _} =
               Jarvis.revise_model_question(server, "work", question["id"], 0, %{
                 "status" => "resolved",
                 "resolution" => "Fixture answer."
               })

      advance(clock)
      assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 3)
      assert {:error, :unknown_history_summary} = Jarvis.history_summary(server, "work", id)

      assert {:ok, %{"interpretations" => [], "questions" => questions}} =
               Jarvis.world_model(server, "work")

      refute Enum.any?(questions, &(&1["id"] == question["id"]))
    after
      GenServer.stop(server)
    end
  end
end
