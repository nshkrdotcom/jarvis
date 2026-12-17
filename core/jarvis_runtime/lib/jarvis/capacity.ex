defmodule Jarvis.Capacity do
  @moduledoc "Profile-local ownership of physical execution, independent of publication authority."
  use GenServer

  @impl true
  defdelegate format_status(status), to: Jarvis.Diagnostics, as: :redact_status

  def start_link(owner, blocked \\ false), do: GenServer.start_link(__MODULE__, {owner, blocked})

  def acquire(server, lane, pid, binding, kind),
    do: GenServer.call(server, {:acquire, lane, pid, binding, kind})

  def holder?(server, lane, pid, binding, kind),
    do: GenServer.call(server, {:holder, lane, pid, binding, kind})

  def phase(server, lane, pid, binding, kind, phase),
    do: GenServer.call(server, {:phase, lane, pid, binding, kind, phase})

  def release(server, lane, pid, binding, kind),
    do: GenServer.call(server, {:release, lane, pid, binding, kind})

  def status(server), do: GenServer.call(server, :status)

  # Atomically reserve projection plus model for full Hindsight
  # when it uses the same physical engine. Hold until async settlement is proven.
  def acquire_memory(server, pid, binding),
    do: GenServer.call(server, {:acquire_memory, pid, binding})

  def release_memory(server, pid, binding),
    do: GenServer.call(server, {:release_memory, pid, binding})

  @impl true
  def init({owner, blocked}) do
    Process.flag(:sensitive, true)
    Process.monitor(owner)
    {:ok, %{owner: owner, slots: %{}, blocked: blocked}}
  end

  @impl true
  def handle_call({:acquire, lane, pid, binding, kind}, {owner, _}, %{owner: owner} = s)
      when lane in [:model, :projection] and is_pid(pid) do
    if Map.has_key?(s.slots, lane) or blocked?(s, lane, kind) do
      {:reply, {:error, :busy}, s}
    else
      slot = %{
        pid: pid,
        binding: binding,
        kind: kind,
        monitor: Process.monitor(pid),
        phase: :reserved
      }

      {:reply, :ok, put_in(s.slots[lane], slot)}
    end
  end

  def handle_call({:holder, lane, pid, binding, kind}, {owner, _}, %{owner: owner} = s),
    do: {:reply, matches?(s.slots[lane], pid, binding, kind), s}

  def handle_call({:phase, lane, pid, binding, kind, phase}, {owner, _}, %{owner: owner} = s) do
    slot = s.slots[lane]

    if matches?(slot, pid, binding, kind) and transition?(slot.phase, phase) do
      {:reply, :ok, put_in(s.slots[lane].phase, phase)}
    else
      {:reply, {:error, :denied}, s}
    end
  end

  def handle_call({:release, lane, pid, binding, kind}, {owner, _}, %{owner: owner} = s) do
    if matches?(s.slots[lane], pid, binding, kind) do
      {:reply, :ok, drop(s, lane)}
    else
      {:reply, {:error, :denied}, s}
    end
  end

  def handle_call(:status, {owner, _}, %{owner: owner} = s),
    do:
      {:reply,
       %{
         model_busy: Map.has_key?(s.slots, :model),
         projection_busy: Map.has_key?(s.slots, :projection),
         model_quarantined: s.blocked
       }, s}

  def handle_call({:acquire_memory, pid, binding}, {owner, _} = from, %{owner: owner} = s)
      when is_pid(pid) do
    if map_size(s.slots) == 0 and not s.blocked do
      {:reply, :ok, next} = handle_call({:acquire, :model, pid, binding, :memory}, from, s)
      handle_call({:acquire, :projection, pid, binding, :memory}, from, next)
    else
      {:reply, {:error, :busy}, s}
    end
  end

  def handle_call({:release_memory, pid, binding}, {owner, _}, %{owner: owner} = s) do
    if Enum.all?([:model, :projection], &matches?(s.slots[&1], pid, binding, :memory)) do
      {:reply, :ok, s |> drop(:model) |> drop(:projection)}
    else
      {:reply, {:error, :denied}, s}
    end
  end

  def handle_call(_, _, s), do: {:reply, {:error, :denied}, s}

  @impl true
  def handle_info({:DOWN, _, :process, owner, _}, %{owner: owner} = s), do: {:stop, :shutdown, s}

  def handle_info({:DOWN, ref, :process, pid, _}, s) do
    case Enum.find(s.slots, fn {_, slot} -> slot.monitor == ref and slot.pid == pid end) do
      {lane, _} -> {:noreply, drop(s, lane)}
      nil -> {:noreply, s}
    end
  end

  def handle_info(_, s), do: {:noreply, s}

  defp blocked?(s, :model, _), do: s.blocked
  defp blocked?(_, _, _), do: false

  defp matches?(%{pid: pid, binding: binding, kind: kind}, pid, binding, kind), do: true
  defp matches?(_, _, _, _), do: false
  defp transition?(:reserved, :issued), do: true
  defp transition?(:issued, phase) when phase in [:returned, :uncertain], do: true
  defp transition?(_, _), do: false

  defp drop(s, lane) do
    {slot, slots} = Map.pop(s.slots, lane)
    Process.demonitor(slot.monitor, [:flush])
    # A dead worker before provider invocation, or after a positively returned
    # invocation, is not a physical capacity failure. An issued model call with
    # unknown settlement is not silently retried.
    blocked = s.blocked or (lane == :model and slot.phase in [:issued, :uncertain])
    send(s.owner, {:capacity_changed, self()})
    %{s | slots: slots, blocked: blocked}
  end
end
