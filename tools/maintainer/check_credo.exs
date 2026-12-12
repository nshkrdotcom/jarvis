{opts, args} = OptionParser.parse!(System.argv(), strict: [full: :boolean])

{repo, revision, paths} =
  case args do
    ["jarvis"] ->
      {"../..", "bd4fbf4", ~w(core apps/jarvis)}

    ["menu-nook"] ->
      {"../../../menu-nook", "df5ed7b", ~w(examples/desktop sdk/provider)}

    _ ->
      Mix.raise("Usage: mix run --no-start check_credo.exs jarvis|menu-nook [--full]")
  end

File.cd!(Path.expand(repo, __DIR__))
unless File.regular?(".credo.exs"), do: Mix.raise("Missing project Credo configuration")

if opts[:full] do
  Credo.CLI.main(["suggest", "--all", "--no-color"])
else
  baseline =
    Path.join(System.tmp_dir!(), "credo-" <> Base.url_encode64(:crypto.strong_rand_bytes(12)))
    |> Path.expand()

  File.mkdir!(baseline)

  try do
    {zip, 0} =
      System.cmd("git", [
        "-c",
        "core.autocrlf=false",
        "archive",
        "--format=zip",
        revision,
        "--" | paths
      ])

    {:ok, _} = :zip.extract(zip, cwd: String.to_charlist(baseline))

    # Apply the same source paths and checks to both trees.
    File.cp!(".credo.exs", Path.join(baseline, ".credo.exs"))

    Credo.CLI.main(["diff", "--all", "--from-dir", baseline, "--no-color"])
  after
    File.rm_rf!(baseline)
  end
end
