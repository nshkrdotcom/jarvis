defmodule Jarvis.Maintainer.MixProject do
  use Mix.Project

  def project do
    [
      app: :jarvis_maintainer,
      version: "0.0.0",
      elixir: "~> 1.18",
      deps: [{:credo, "1.7.19", runtime: false}, {:weld, "~> 0.20.4", runtime: false}]
    ]
  end
end
