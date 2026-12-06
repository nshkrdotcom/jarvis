core = if File.dir?(Path.join(__DIR__, "core")), do: "core", else: "../../core"

[inputs: ["mix.exs", "{lib,test,examples}/**/*.{ex,exs}", "#{core}/*/lib/**/*.{ex,exs}"]]
