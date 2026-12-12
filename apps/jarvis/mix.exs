defmodule Jarvis.MixProject do
  use Mix.Project

  @contract __DIR__ |> Path.join("priv/contract.json") |> File.read!() |> JSON.decode!()
  @version Map.fetch!(@contract, "package")
  @source_url "https://github.com/nshkrdotcom/jarvis"
  @components ~w(jarvis_contracts jarvis_core jarvis_runtime jarvis_cognition)

  def project do
    [
      app: :jarvis,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: source_paths(),
      deps: deps(),
      description: "Platform-independent deterministic cognitive runtime for Elixir hosts.",
      package: package(),
      docs: docs(),
      aliases: aliases()
    ]
  end

  # Hosts own the lifecycle. Nothing starts merely because the dependency is loaded.
  def application, do: [extra_applications: [:logger, :crypto]]

  defp source_paths do
    root = if staged?(), do: "core", else: Path.expand("../../core", __DIR__)
    ["lib" | Enum.map(@components, &Path.join([root, &1, "lib"]))]
  end

  defp staged?, do: File.dir?(Path.join(__DIR__, "core/jarvis_core/lib"))

  defp deps do
    runtime = [
      {:inference, "0.6.0"},
      {:exqlite, "0.40.0"},
      {:ecto, "3.15.0"},
      {:ecto_sql, "3.15.0"},
      {:ecto_sqlite3, "0.27.0"},
      {:oban, "2.24.2"},
      {:req, "0.7.5"},
      {:telemetry, "1.4.3"}
    ]

    if staged?(),
      do: runtime ++ [{:ex_doc, "~> 0.40.5", only: :dev, runtime: false}],
      else: runtime
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib core priv assets examples mix.exs README.md LICENSE CHANGELOG.md)
    ]
  end

  defp docs do
    [
      main: "readme",
      logo: "assets/jarvis.svg",
      source_url: @source_url,
      source_ref: "v#{@version}",
      extras: ["README.md", "CHANGELOG.md", "LICENSE"]
    ]
  end

  # A source checkout compiles sibling components. Publishing must use the
  # self-contained staged layout so Hex never ships an incomplete source tree.
  defp aliases do
    if staged?() do
      []
    else
      ["hex.build": [&stage_required/1], "hex.publish": [&stage_required/1]]
    end
  end

  defp stage_required(_args) do
    Mix.raise(
      "Stage the package first: from the repository root run elixir scripts/stage_hex.exs"
    )
  end
end
