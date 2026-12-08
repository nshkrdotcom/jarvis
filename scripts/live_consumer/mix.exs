defmodule Jarvis.LiveConsumer.MixProject do
  use Mix.Project

  def project do
    root = System.get_env("ROOT") || Path.expand("../..", __DIR__)

    [
      app: :jarvis_live_smoke,
      version: "0.1.0",
      elixir: "~> 1.18",
      deps: [
        {:jarvis, path: Path.join(root, "apps/jarvis")},
        {:exqlite, "0.40.0"},
        {:ollixir, "0.2.1"}
      ]
    ]
  end
end
