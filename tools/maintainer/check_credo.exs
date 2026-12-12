repo =
  case System.argv() do
    ["jarvis"] -> "../.."
    ["menu-nook"] -> "../../../menu-nook"
    _ -> Mix.raise("Usage: mix run --no-start check_credo.exs jarvis|menu-nook")
  end

File.cd!(Path.expand(repo, __DIR__))
unless File.regular?(".credo.exs"), do: Mix.raise("Missing project Credo configuration")
Credo.CLI.main(["suggest", "--all", "--no-color"])
