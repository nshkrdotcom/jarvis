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

  @tag :live
  @tag :slow
  @tag reason: "A real Git process and checkout establish scan correlation across SQLite restart."
  @tag timeout: 90_000
  test "a correlated Git scan, checkpoint and overdue reminder survive restart" do
    git = System.find_executable("git") || flunk("Git must be on PATH")

    dir =
      Path.join(System.tmp_dir!(), "jarvis-smoke-" <> Base.encode16(:crypto.strong_rand_bytes(8)))

    File.mkdir!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    if match?({:unix, _}, :os.type()), do: File.chmod!(dir, 0o700)
    checkout = Path.join(dir, "repo")
    hooks = Path.join(dir, "hooks")
    File.mkdir!(hooks)

    env = [
      {"GIT_CONFIG_NOSYSTEM", "1"},
      {"GIT_CONFIG_GLOBAL", if(match?({:win32, _}, :os.type()), do: "NUL", else: "/dev/null")}
    ]

    assert {_, 0} = System.cmd(git, ["init", "-q", "-b", "main", checkout], env: env)

    assert {_, 0} =
             System.cmd(
               git,
               [
                 "-C",
                 checkout,
                 "-c",
                 "core.hooksPath=" <> hooks,
                 "-c",
                 "commit.gpgsign=false",
                 "-c",
                 "user.name=Fixture",
                 "-c",
                 "user.email=test@example.invalid",
                 "commit",
                 "--quiet",
                 "--allow-empty",
                 "-m",
                 "Initial scan"
               ],
               env: env
             )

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

    # Advance the host clock while stopped so recovery must observe an overdue reminder.
    {:ok, restarted} = Jarvis.start_link(Keyword.put(opts, :wall_clock, fn -> due + 100 end))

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

  defp wait_verified(server, id) do
    Jarvis.TestEvents.commit(server, fn ->
      case Jarvis.job(server, id) do
        {:ok,
         %{
           job: %{"id" => ^id, "status" => "verified"},
           receipt: %{"operation_id" => ^id, "status" => "verified"}
         }} ->
          {:done, :ok}

        {:ok, %{job: %{"status" => status}}} when status in ["pending", "running"] ->
          :wait

        _ ->
          flunk("operation did not produce a verified receipt")
      end
    end)
  end

  defp wait_outbox(server) do
    Jarvis.TestEvents.commit(server, fn ->
      case Jarvis.outbox(server) do
        {:ok, []} ->
          :wait

        {:ok, events} ->
          {:done, events}

        _ ->
          flunk("outbox unavailable")
      end
    end)
  end
end
