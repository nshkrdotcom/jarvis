Code.require_file("../examples/git_scan.exs", __DIR__)

defmodule Jarvis.GitScanTest do
  use ExUnit.Case, async: true
  alias Jarvis.ExampleHost.GitScan

  test "parser counts without preserving paths or upstream" do
    data =
      Enum.join(
        [
          "# branch.head main",
          "# branch.upstream private/remote",
          "1 M. ignored secret.txt",
          "1 .M ignored other.txt",
          "? untracked.txt",
          "u UU ignored conflict.txt",
          ""
        ],
        <<0>>
      )

    assert {:ok,
            %{
              "branch" => "main",
              "staged" => 1,
              "modified" => 1,
              "untracked" => 1,
              "conflicted" => 1
            } = facts} = GitScan.parse(data)

    refute inspect(facts) =~ "secret.txt"
    refute inspect(facts) =~ "remote"
  end

  test "reference scanner uses a real enrolled checkout when Git is installed" do
    if git = System.find_executable("git") do
      dir =
        Path.join(
          System.tmp_dir!(),
          "jarvis-git-" <> Integer.to_string(System.unique_integer([:positive]))
        )

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      assert {_, 0} = System.cmd(git, ["init", "-q", dir])
      File.write!(Path.join(dir, "fixture.txt"), "synthetic")
      registry = start_supervised!({Agent, fn -> %{git: git, projects: %{"nook" => dir}} end})
      assert {:ok, %{"untracked" => 1}} = GitScan.scan("nook", "scan", registry)
      assert {:error, _} = GitScan.scan("not-enrolled", "scan", registry)
    end
  end

  @tag :real_checkout
  @tag timeout: 90_000
  test "operator-selected checkout, correlated scan, checkpoint and overdue reminder survive restart" do
    git = System.fetch_env!("JARVIS_SMOKE_GIT")
    checkout = System.fetch_env!("JARVIS_SMOKE_CHECKOUT")
    parent = System.fetch_env!("JARVIS_SMOKE_PRIVATE_PARENT")

    unless Enum.all?([git, checkout, parent], &(Path.type(&1) == :absolute)) and
             File.regular?(git) and File.dir?(parent) and
             File.exists?(Path.join(checkout, ".git")) do
      flunk("use an absolute trusted Git executable, checkout root and private parent")
    end

    # This is an explicit maintainer test, not a production enrollment validator.
    # Windows inherits ACLs from the pre-qualified private parent.
    dir = Path.join(parent, "jarvis-smoke-" <> Base.encode16(:crypto.strong_rand_bytes(8)))
    File.mkdir!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    if match?({:unix, _}, :os.type()), do: File.chmod!(dir, 0o700)

    registry =
      start_supervised!({Agent, fn -> %{git: git, projects: %{"checkout" => checkout}} end})

    opts = [
      profile: "checkout-smoke",
      projects: ["checkout"],
      store: {Jarvis.Store.SQLite, Path.join(dir, "profile.sqlite3")},
      executor: {GitScan, registry}
    ]

    {:ok, server} = Jarvis.start_link(opts)

    {facts, due} =
      try do
        assert Jarvis.snapshot(server).durable?
        assert {:ok, %{status: :accepted}} = Jarvis.scan(server, "scan", "checkout")
        wait_verified(server, "scan")

        assert {:ok, %{"facts" => %{"scan" => facts, "scan_stale" => false}}} =
                 Jarvis.recall(server, "checkout")

        assert Jarvis.Core.Ledger.valid_scan?(Map.delete(facts, "scanned_at_ms"))

        approve(server, "note", "checkpoint.save", %{
          "project_id" => "checkout",
          "text" => "Maintainer smoke checkpoint"
        })

        due = System.system_time(:millisecond) + 10_000

        approve(server, "reminder", "reminder.create", %{
          "project_id" => "checkout",
          "label" => "Maintainer smoke reminder",
          "due_at_ms" => due,
          "timezone" => "UTC"
        })

        assert {:ok, []} = Jarvis.outbox(server)
        {facts, due}
      after
        GenServer.stop(server)
      end

    # The runtime is stopped when the real wall-clock due instant passes.
    remaining = due - System.system_time(:millisecond)
    assert remaining in 1..10_000
    Process.sleep(remaining + 100)
    {:ok, restarted} = Jarvis.start_link(opts)

    accepted =
      try do
        assert {:ok,
                %{
                  "facts" => %{"scan" => ^facts, "scan_stale" => true},
                  "checkpoint" => %{"text" => "Maintainer smoke checkpoint"}
                }} = Jarvis.recall(restarted, "checkout")

        wait_verified(restarted, "scan")
        wait_verified(restarted, "note")
        wait_verified(restarted, "reminder")

        assert [%{"id" => "reminder", "label" => "Jarvis reminder", "delivery" => "pending"}] =
                 wait_outbox(restarted)

        # A test host admits transport only; there is no native display evidence.
        assert :ok = Jarvis.acknowledge_notification(restarted, "reminder", "delivered_to_host")
        assert {:ok, [event]} = Jarvis.outbox(restarted)
        event
      after
        GenServer.stop(restarted)
      end

    {:ok, restarted} = Jarvis.start_link(opts)

    try do
      assert :ok = Jarvis.acknowledge_notification(restarted, "reminder", "delivered_to_host")
      assert {:ok, [^accepted]} = Jarvis.outbox(restarted)
      assert accepted["delivery"] == "delivered_to_host"

      assert {:ok, [%{"id" => "reminder", "status" => "ready"}]} =
               Jarvis.list(restarted, "reminders", "checkout")
    after
      GenServer.stop(restarted)
    end
  end

  defp approve(server, id, capability, args) do
    assert {:ok, %{digest: digest}} = Jarvis.prepare(server, id, capability, 1, args)
    assert {:ok, %{status: :accepted}} = Jarvis.confirm(server, id, digest)
    wait_verified(server, id)
  end

  defp wait_verified(server, id, attempts \\ 400)
  defp wait_verified(_, _, 0), do: flunk("operation did not settle")

  defp wait_verified(server, id, attempts) do
    case Jarvis.job(server, id) do
      {:ok,
       %{
         job: %{"id" => ^id, "status" => "verified"},
         receipt: %{"operation_id" => ^id, "status" => "verified"}
       }} ->
        :ok

      {:ok, %{job: %{"status" => status}}} when status in ["pending", "running"] ->
        Process.sleep(50)
        wait_verified(server, id, attempts - 1)

      _ ->
        flunk("operation did not produce a verified receipt")
    end
  end

  defp wait_outbox(server, attempts \\ 100)
  defp wait_outbox(_, 0), do: flunk("overdue reminder did not enter outbox")

  defp wait_outbox(server, attempts) do
    case Jarvis.outbox(server) do
      {:ok, []} ->
        Process.sleep(50)
        wait_outbox(server, attempts - 1)

      {:ok, events} ->
        events

      _ ->
        flunk("outbox unavailable")
    end
  end
end
