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
end
