defmodule Jarvis.ExampleHost.GitScan do
  @moduledoc "Reference host-side read-only scanner. Load deliberately in a host; not part of the Jarvis library or its authority surface."
  @behaviour Jarvis.Host.Executor
  @max_output 262_144
  @timeout 10_000

  @impl true
  def scan(project, _operation_id, registry) when is_pid(registry) or is_atom(registry) do
    {git, path} =
      Agent.get(
        registry,
        fn %{git: git, projects: projects} -> {git, Map.get(projects, project)} end,
        2_000
      )

    with true <- is_binary(path),
         true <- local_absolute?(git) and File.regular?(git),
         true <- local_absolute?(path) and File.dir?(path),
         {:ok, output} <- read_status(git, path),
         {:ok, facts} <- parse(output) do
      {:ok, facts}
    else
      _ -> {:error, :scan_unavailable}
    end
  rescue
    _ -> {:error, :scan_unavailable}
  end

  def scan(_, _, _), do: {:error, :invalid_host_config}

  defp local_absolute?(path) when is_binary(path) do
    Path.type(path) == :absolute and not String.starts_with?(path, ["//", "\\\\"])
  end

  defp local_absolute?(_), do: false

  defp read_status(git, path) do
    # The host supplies trusted executable and enrolled directory. No shell, no
    # caller-supplied flags, no network, no file contents, no submodule traversal.
    args = [
      "--no-optional-locks",
      "-c",
      "core.fsmonitor=false",
      "-c",
      "core.untrackedCache=false",
      "-c",
      "status.submoduleSummary=false",
      "-C",
      path,
      "status",
      "--porcelain=v2",
      "-z",
      "--branch",
      "--untracked-files=normal",
      "--ignore-submodules=all",
      "--no-renames",
      "--no-ahead-behind"
    ]

    env = [
      {~c"GIT_TERMINAL_PROMPT", ~c"0"},
      {~c"GIT_OPTIONAL_LOCKS", ~c"0"},
      {~c"GIT_CONFIG_COUNT", ~c"0"},
      {~c"GIT_CONFIG_PARAMETERS", false},
      {~c"GIT_DIR", false},
      {~c"GIT_WORK_TREE", false},
      {~c"GIT_INDEX_FILE", false},
      {~c"GIT_COMMON_DIR", false},
      {~c"GIT_OBJECT_DIRECTORY", false},
      {~c"GIT_ALTERNATE_OBJECT_DIRECTORIES", false}
    ]

    port =
      Port.open({:spawn_executable, String.to_charlist(git)}, [
        :binary,
        :exit_status,
        :use_stdio,
        :stderr_to_stdout,
        {:args, Enum.map(args, &String.to_charlist/1)},
        {:env, env}
      ])

    try do
      collect(port, [], 0, System.monotonic_time(:millisecond) + @timeout)
    after
      if Port.info(port), do: Port.close(port)
    end
  end

  defp collect(port, chunks, bytes, deadline) do
    remaining = max(0, deadline - System.monotonic_time(:millisecond))

    receive do
      {^port, {:data, chunk}} ->
        next = bytes + byte_size(chunk)

        if next <= @max_output and remaining > 0,
          do: collect(port, [chunk | chunks], next, deadline),
          else: {:error, :output_or_time_limit}

      {^port, {:exit_status, 0}} ->
        {:ok, IO.iodata_to_binary(Enum.reverse(chunks))}

      {^port, {:exit_status, _}} ->
        {:error, :git_failed}
    after
      remaining -> {:error, :git_timeout}
    end
  end

  @doc "Parse fixed Git porcelain-v2 NUL-delimited records; discard all names and upstream details."
  def parse(binary) when is_binary(binary) and byte_size(binary) <= @max_output do
    records = :binary.split(binary, <<0>>, [:global])

    initial = %{
      "branch" => nil,
      "staged" => 0,
      "modified" => 0,
      "untracked" => 0,
      "conflicted" => 0
    }

    result =
      Enum.reduce_while(records, {:ok, initial, false}, fn record, {:ok, acc, head?} ->
        case record do
          <<"# branch.head ", branch::binary>> ->
            if Jarvis.Contract.text?(branch, 256) do
              {:cont,
               {:ok, Map.put(acc, "branch", if(branch == "(detached)", do: nil, else: branch)),
                true}}
            else
              {:halt, {:error, :invalid_branch}}
            end

          <<"# ", _::binary>> ->
            {:cont, {:ok, acc, head?}}

          <<"1 ", x, y, " ", _::binary>> ->
            acc = if x != ?., do: Map.update!(acc, "staged", &(&1 + 1)), else: acc
            acc = if y != ?., do: Map.update!(acc, "modified", &(&1 + 1)), else: acc
            {:cont, {:ok, acc, head?}}

          <<"u ", _::binary>> ->
            {:cont, {:ok, Map.update!(acc, "conflicted", &(&1 + 1)), head?}}

          <<"? ", _::binary>> ->
            {:cont, {:ok, Map.update!(acc, "untracked", &(&1 + 1)), head?}}

          "" ->
            {:cont, {:ok, acc, head?}}

          _ ->
            {:halt, {:error, :invalid_git_status}}
        end
      end)

    case result do
      {:ok, facts, true} ->
        if Jarvis.Core.Ledger.valid_scan?(facts), do: {:ok, facts}, else: {:error, :invalid_facts}

      _ ->
        {:error, :invalid_git_status}
    end
  end

  def parse(_), do: {:error, :invalid_git_status}
end
