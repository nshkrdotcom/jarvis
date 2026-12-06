defmodule Jarvis.Workspace.MixProject do
  use Mix.Project

  def project do
    [
      app: :jarvis_workspace,
      version: "0.0.0",
      elixir: "~> 1.18",
      deps: [{:blitz, "0.6.0", only: [:dev, :test], runtime: false}],
      blitz_workspace: [
        root: __DIR__,
        projects: ["apps/jarvis"],
        tasks: [
          format: [args: ["format", "--check-formatted"]],
          compile: [args: ["compile", "--warnings-as-errors"]],
          test: [args: ["test"], mix_env: :test]
        ]
      ]
    ]
  end
end
