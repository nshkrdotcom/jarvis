ExUnit.start(exclude: [:live, :slow])

defmodule Jarvis.TestInference do
  @moduledoc false

  def route(object, id \\ "mock") when is_map(object) do
    %Jarvis.Cognition.Route{
      id: id,
      mode: :test,
      destination: "in-process fixture",
      account: "fixture",
      qualified?: true,
      structured?: true,
      client:
        Inference.Client.new!(
          adapter: Inference.Adapters.Mock,
          model: "fixture",
          adapter_opts: [response_object: object]
        )
    }
  end
end

defmodule Jarvis.TestEvents do
  @moduledoc false
  import ExUnit.Assertions

  def job(server, id) do
    commit(server, fn ->
      case Jarvis.job(server, id) do
        {:ok, %{job: %{"status" => status}}} when status in ~w(pending running) -> :wait
        {:ok, record} -> {:done, record}
        error -> flunk("job lookup failed: #{inspect(error)}")
      end
    end)
  end

  def expect_job(server, id, status) do
    assert %{job: %{"status" => ^status}} = job(server, id)
    :ok
  end

  def commit(server, read), do: after_event(server, [:jarvis, :ledger, :committed], read)

  # Subscribe before reading so even a transition concurrent with the first
  # read is observable. Events only wake the reader. Assertions use the API.
  def after_event(server, event, read) do
    id = make_ref()
    instance = GenServer.whereis(server)
    assert is_pid(instance)
    :ok = :telemetry.attach(id, event, &__MODULE__.notify/4, {instance, self(), id})

    try do
      await(read, id, System.monotonic_time(:millisecond) + 5_000)
    after
      :telemetry.detach(id)
    end
  end

  def notify(_, _, %{instance: pid}, {pid, reader, id}), do: send(reader, id)
  def notify(_, _, _, _), do: :ok

  defp await(read, id, deadline) do
    case read.() do
      {:done, value} ->
        value

      :wait ->
        remaining = max(0, deadline - System.monotonic_time(:millisecond))

        receive do
          ^id -> await(read, id, deadline)
        after
          remaining -> flunk("timed out waiting for the instance transition")
        end
    end
  end
end
