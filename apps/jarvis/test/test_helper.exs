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

# Real controller principal: execute public transitions in the monitored
# process, and forward authority notifications to the integration test.
defmodule Jarvis.TestController do
  @moduledoc false
  use GenServer

  def start_link(test), do: GenServer.start_link(__MODULE__, test)
  def control(pid, gate, frame), do: GenServer.call(pid, {gate, frame})

  @impl true
  def init(test), do: {:ok, test}

  @impl true
  def handle_call({gate, frame}, _, test),
    do: {:reply, Jarvis.collection_state(gate, frame), test}

  @impl true
  def handle_info({event, _gate} = message, test)
      when event in [:jarvis_authority_closed, :jarvis_authority_drained] do
    send(test, message)
    {:noreply, test}
  end
end
