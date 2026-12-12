%{
  configs: [
    %{
      name: "default",
      files: %{
        included: [
          "core/*/lib/**/*.ex",
          "apps/jarvis/lib/**/*.ex",
          "apps/jarvis/test/**/*.exs",
          "apps/jarvis/mix.exs"
        ]
      }
    }
  ]
}
