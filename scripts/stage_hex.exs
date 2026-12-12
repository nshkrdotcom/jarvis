# Run from anywhere with `elixir path/to/scripts/stage_hex.exs`.
# Only a fresh staging directory is created; existing data is never deleted.
root = Path.expand("..", __DIR__)
app = Path.join(root, "apps/jarvis")

destination =
  case System.argv() do
    [] -> Path.join(root, "dist/jarvis")
    [path] -> Path.expand(path)
    _ -> raise "Usage: elixir scripts/stage_hex.exs [destination]"
  end

components = ~w(jarvis_contracts jarvis_core jarvis_runtime jarvis_cognition)

File.mkdir_p!(Path.dirname(destination))

case File.mkdir(destination) do
  :ok ->
    :ok

  {:error, :eexist} ->
    raise "Staging directory already exists: #{destination}. Inspect and remove or move it first."

  {:error, reason} ->
    raise "Cannot create staging directory: #{inspect(reason)}"
end

for name <-
      ~w(mix.exs mix.lock README.md LICENSE CHANGELOG.md .formatter.exs lib priv assets test examples) do
  File.cp_r!(Path.join(app, name), Path.join(destination, name))
end

for component <- components do
  source = Path.join([root, "core", component])
  target = Path.join([destination, "core", component])
  File.mkdir_p!(target)
  File.cp!(Path.join(source, "README.md"), Path.join(target, "README.md"))
  File.cp_r!(Path.join(source, "lib"), Path.join(target, "lib"))
end

File.mkdir_p!(Path.join(destination, "build_support"))

File.cp!(
  Path.join(root, "build_support/weld.exs"),
  Path.join(destination, "build_support/weld.exs")
)

IO.puts("Self-contained package source staged in #{destination}")
IO.puts("Run mix test and, after installing Hex, mix hex.build from that directory.")
