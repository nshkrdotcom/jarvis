defmodule Jarvis.Workspace.MixProject do
  use Mix.Project

  @compile {:no_warn_undefined, Blitz.MixWorkspace}

  def project do
    [
      app: :jarvis_workspace,
      version: "0.0.0",
      elixir: "~> 1.18",
      deps: [{:blitz, "0.6.0", runtime: false}],
      aliases: [
        setup: &setup/1,
        format: &format/1,
        compile: &compile/1,
        test: &test/1,
        quality: &quality/1
      ],
      blitz_workspace: [
        root: __DIR__,
        projects: ["apps/jarvis"],
        tasks: [
          deps_get: [args: ["deps.get"], mix_env: :dev, preflight?: false],
          format: [args: ["format", "--force"], preflight?: false],
          format_check: [args: ["format", "--check-formatted"], preflight?: false],
          compile: [args: ["compile", "--warnings-as-errors"]],
          compile_prod: [args: ["compile", "--warnings-as-errors"], mix_env: :prod],
          test: [args: ["test", "--warnings-as-errors"], mix_env: :test]
        ]
      ]
    ]
  end

  def cli do
    [preferred_envs: [setup: :dev, format: :dev, compile: :dev, test: :dev, quality: :dev]]
  end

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

    workspace =
      Mix.Project.config()[:blitz_workspace]
      |> Keyword.put(:projects, ["apps/jarvis", "tools/maintainer"])

    Blitz.MixWorkspace.run!(workspace, :deps_get, lock_args)
  end

  defp format(args) do
    check_environment!()

    # Explicit paths, stdin and custom formatter files are relative to the root.
    # Workspace-wide requests also run in the application project, whose
    # formatter includes the sibling core components.
    if workspace_format?(args) do
      if "--check-formatted" in args do
        workspace_task("format_check", List.delete(args, "--check-formatted"))
      else
        workspace_task("format", args)
      end
    end

    # Preserve root scripts and maintainer files. Force a full pass so an
    # overlaid file with an older timestamp cannot bypass the write formatter.
    Mix.Tasks.Format.run(["--force" | args])
  end

  defp workspace_format?(args) do
    Enum.all?(args, &String.starts_with?(&1, "--")) and
      not Enum.any?(args, &String.starts_with?(&1, ["--dot-formatter", "--stdin-filename"]))
  end

  defp compile(args) do
    # Keep Mix's root compiler available for its own internal tooling and
    # non-compiling invocations, while compiling the actual app through Blitz.
    unless "--no-compile" in args or "--list" in args do
      workspace_task("compile", args)
    end

    Mix.Tasks.Compile.run(args)
  end

  defp test(args) do
    args =
      case args do
        ["--project", "apps/jarvis" | rest] -> rest
        ["--project" | _] -> Mix.raise("Select --project apps/jarvis")
        _ -> args
      end

    workspace_task("test", Enum.drop_while(args, &(&1 == "--")))
  end

  defp quality(args) when args in [[], ["--release"]] do
    format(["--check-formatted"])
    workspace_task("compile", [])
    test([])

    if args == ["--release"], do: workspace_task("compile_prod", [])
  end

  defp quality(_), do: Mix.raise("Usage: mix quality [--release]")

  defp workspace_task(task, args) do
    check_environment!()
    Mix.Task.run("loadpaths")
    Mix.Task.run("blitz.workspace", [task, "--" | args])
  end

  defp check_environment! do
    for name <- ~w(MIX_BUILD_PATH MIX_BUILD_ROOT MIX_DEPS_PATH MIX_EXS MIX_LOCKFILE),
        System.get_env(name) do
      Mix.raise("Unset #{name}; each workspace project owns its build and dependency paths")
    end
  end
end
