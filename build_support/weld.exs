[
  schema: 2,
  workspace: [root: "..", projects: ["."]],
  artifacts: [
    jarvis: [
      layout: :preserve,
      roots: ["."],
      preserve: [
        files:
          ~w(mix.exs mix.lock .formatter.exs lib core assets test examples README.md LICENSE CHANGELOG.md)
      ],
      verify: [hex_publish_check: false]
    ]
  ]
]
