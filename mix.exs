defmodule Jarvis.Workspace.MixProject do
  use Mix.Project

  @compile {:no_warn_undefined, Blitz}

  def project do
    [
      app: :jarvis_workspace,
      version: "0.0.0",
      elixir: "~> 1.18",
      deps: [{:blitz, "0.6.0", only: [:dev, :test], runtime: false}],
      aliases: [setup: &setup/1, test: &test/1, quality: &quality/1],
      blitz_workspace: [
        root: __DIR__,
        projects: ["apps/jarvis"],
        tasks: [
          format: [args: ["format", "--check-formatted"]],
          compile: [args: ["compile", "--warnings-as-errors"]],
          compile_prod: [args: ["compile", "--warnings-as-errors"], mix_env: :prod],
          test: [args: ["test", "--warnings-as-errors"], mix_env: :test]
        ]
      ]
    ]
  end

  def cli, do: [preferred_envs: [setup: :dev, test: :dev, quality: :dev]]

  defp setup(args) do
    lock_args =
      case args do
        [] -> []
        ["--locked"] -> ["--check-locked"]
        _ -> Mix.raise("Usage: mix setup [--locked]")
      end

    check_environment!()
    Mix.Task.run("deps.get", lock_args)
    Mix.Task.run("loadpaths")

    commands =
      for project <- ["apps/jarvis", "tools/maintainer"] do
        Blitz.command(
          id: project,
          command: "mix",
          args: ["deps.get" | lock_args],
          cd: Path.join(__DIR__, project),
          env: %{"MIX_ENV" => "dev"}
        )
      end

    Blitz.run!([%{commands: commands}])
  end

  defp test(args) do
    args =
      case args do
        ["--project", "apps/jarvis" | rest] -> rest
        ["--project" | _] -> Mix.raise("Select --project apps/jarvis")
        _ -> args
      end

    check_environment!()
    Mix.Task.run("loadpaths")
    Mix.Task.run("blitz.workspace", ["test", "--" | Enum.drop_while(args, &(&1 == "--"))])
  end

  defp quality(args) when args in [[], ["--release"]] do
    check_environment!()
    Mix.Task.run("loadpaths")
    Mix.Task.run("format", ["--check-formatted"])
    Mix.Task.run("blitz.workspace", ["compile"])
    test([])

    if args == ["--release"], do: Mix.Task.run("blitz.workspace", ["compile_prod"])
  end

  defp quality(_), do: Mix.raise("Usage: mix quality [--release]")

  defp check_environment! do
    for name <- ~w(MIX_BUILD_PATH MIX_BUILD_ROOT MIX_DEPS_PATH MIX_EXS MIX_LOCKFILE),
        System.get_env(name) do
      Mix.raise("Unset #{name}; each workspace project owns its build and dependency paths")
    end
  end
end
