defmodule Jarvis.ProfileGateTest do
  use ExUnit.Case, async: true
  alias Jarvis.Core.ActivitySupport.Event
  alias Jarvis.Cognition.Route

  @boot String.duplicate("a", 32)
  @stream {"scope", "desktop", "events"}
  @specification %{wire: 4096, decoded: 8192, representation: "activity.events", locator: "win"}

  defp principal do
    start_supervised!(Supervisor.child_spec({Agent, fn -> nil end}, id: make_ref()))
  end

  defp as_pid(pid, fun), do: Agent.get(pid, fn _ -> fun.() end)

  defp event(id, role, target) do
    %Event{
      ref: id,
      occurrence: id,
      observed_us: 42,
      context: {"scope", "win", 7},
      role: role,
      target: target,
      basis: :observed
    }
  end

  defp setup_gate(grant) do
    cap = :crypto.strong_rand_bytes(32)

    gate =
      start_supervised!(
        {Jarvis.ProfileGate,
         %{
           owner: self(),
           capability: cap,
           grants: %{
             @stream =>
               Map.merge(%{capture: @specification, live_apply: true, owner_display: true}, grant)
           }
         }}
      )

    session = principal()
    manager = principal()
    native = principal()
    assert :ok = Jarvis.register_host(gate, cap, session, manager, native)
    assert {:error, :denied} = Jarvis.register_host(gate, cap, session, manager, native)
    reader = self()

    open = fn ->
      as_pid(manager, fn -> Jarvis.delegate_source(gate, reader, "scope", "desktop", "events") end)
    end

    assert :confirm_arm = as_pid(native, fn -> Jarvis.native_state(gate, {:arming, @boot, 7}) end)
    assert {:error, _} = open.()
    assert :ok = as_pid(native, fn -> Jarvis.native_state(gate, {:confirmed, @boot, 7}) end)
    {gate, session, native, open}
  end

  test "replacement fences the old reader and charges a held page until release" do
    {gate, session, native, offer} = setup_gate(%{})
    assert {:ok, token} = offer.()
    assert {:error, _} = as_pid(session, fn -> Jarvis.open_source(gate, token) end)
    assert {:ok, lease, _} = Jarvis.open_source(gate, token)
    assert {:error, _} = Jarvis.open_source(gate, token)
    assert {:ok, ticket} = Jarvis.reserve_page(gate, lease, @specification)
    assert :ok = Jarvis.begin_read(gate, ticket)
    assert {:ok, other} = offer.()
    assert {:ok, _, _} = Jarvis.open_source(gate, other)
    assert %{usage: %{pages: 1}} = Jarvis.gate_health(gate)
    assert {:error, _} = Jarvis.observe_live(gate, ticket, 1, %{})
    assert :ok = Jarvis.release_page(gate, ticket)
    assert %{usage: %{pages: 0}} = Jarvis.gate_health(gate)
    assert :ok = as_pid(native, fn -> Jarvis.native_state(gate, :stop) end)

    assert {:error, _} =
             as_pid(native, fn -> Jarvis.native_state(gate, {:confirmed, @boot, 7}) end)
  end

  test "independent action pages form a retry only within one uninterrupted window" do
    a = event("a", :invoke, "export")
    b = event("b", :blocker, "export")
    c = event("c", :invoke, "export")
    {first, _, _} = Jarvis.LivePacket.advance([], [a], 0)
    {second, _, _} = Jarvis.LivePacket.advance(first, [b], 1)
    {third, _, result} = Jarvis.LivePacket.advance(second, [c], 2)
    ack = event("d", :queue_ack, "export")

    assert {_, [^c, ^ack], %{relation: :queued, refs: ~w(c d), measured: %{recent: [_, _, _, _]}}} =
             Jarvis.LivePacket.advance(third, [ack], 3)

    assert %{relation: :retry, refs: ~w(a b c), completion: :unknown} = result

    assert %{relation: :unresolved} =
             Jarvis.LivePacket.validate(:retry, ~w(a b c), a.context, [
               a,
               b,
               c,
               event("d", :interaction, nil)
             ])

    for boundary <- [
          event("g", :gap, nil),
          event("f", :focus, nil),
          %{b | context: {"scope", "other", 7}}
        ] do
      {interrupted, _, _} = Jarvis.LivePacket.advance(second, [boundary], 2)
      assert {_, [^c], %{relation: :unresolved}} = Jarvis.LivePacket.advance(interrupted, [c], 3)
    end

    assert {_, [^b, ^c], %{relation: :unresolved}} =
             Jarvis.LivePacket.advance(second, [c], 120_000)
  end

  test "focus stands alone and cannot carry an upstream conclusion" do
    {gate, session, native, offer} = setup_gate(%{})
    {:ok, token} = offer.()
    {:ok, lease, _} = Jarvis.open_source(gate, token)

    deliver = fn packet ->
      {:ok, ticket} = Jarvis.reserve_page(gate, lease, @specification)
      :ok = Jarvis.begin_read(gate, ticket)
      result = Jarvis.observe_live(gate, ticket, 1, packet)
      :ok = Jarvis.release_page(gate, ticket)
      result
    end

    focus = event("f1", :focus, nil)
    assert {:error, _} = deliver.(%{events: [focus], relation: :retry, refs: []})
    assert {:error, _} = deliver.(%{events: [%{focus | observed_us: nil}]})
    assert {:error, _} = deliver.(%{events: [%{focus | context: {"scope", "other", 7}}]})
    assert {:ok, %{handle: handle}} = deliver.(%{events: [focus]})
    view = fn -> as_pid(session, fn -> Jarvis.live_view(gate, handle) end) end

    assert {:ok,
            %{
              measured: %{window: "win", observed_us: 42, role: :focus},
              relation: :unresolved,
              model: :not_applicable
            }} = view.()

    assert {:ok, second} = Jarvis.reserve_page(gate, lease, @specification)
    :ok = Jarvis.begin_read(gate, second)
    action = event("a1", :invoke, "control")
    assert {:ok, %{handle: next}} = Jarvis.observe_live(gate, second, 2, %{events: [action]})
    :ok = Jarvis.release_page(gate, second)
    assert {:ok, %{model: :disabled}} = as_pid(session, fn -> Jarvis.live_view(gate, next) end)

    assert :ok = as_pid(native, fn -> Jarvis.native_state(gate, :stop) end)
    assert {:error, _} = view.()
  end

  test "live receipt retries are exact, bounded and do not recreate withdrawn views" do
    {gate, session, native, offer} = setup_gate(%{})
    {:ok, token} = offer.()
    {:ok, lease, %{next_seq: 1}} = Jarvis.open_source(gate, token)

    send_page = fn first, events ->
      {:ok, ticket} = Jarvis.reserve_page(gate, lease, @specification)
      :ok = Jarvis.begin_read(gate, ticket)

      result =
        Jarvis.observe_live(gate, ticket, first, %{events: events})

      :ok = Jarvis.release_page(gate, ticket)
      result
    end

    a = event("a", :interaction, nil)
    b = event("b", :interaction, nil)
    assert {:error, :cursor_conflict} = send_page.(2, [b])

    assert {:ok, %{first_seq: 1, end_seq: 2, next_seq: 3, handle: handle} = receipt} =
             send_page.(1, [a, b])

    assert {:ok, ^receipt} = send_page.(1, [a, b])
    assert {:error, :replay_conflict} = send_page.(1, [a])
    assert {:error, :replay_conflict} = send_page.(2, [b])

    for position <- 3..10 do
      assert {:ok, %{next_seq: next}} = send_page.(position, [a])
      assert next == position + 1
    end

    assert {:error, :unavailable_range} = send_page.(1, [a, b])
    assert {:error, :denied} = as_pid(session, fn -> Jarvis.live_view(gate, handle) end)
    assert :ok = as_pid(native, fn -> Jarvis.native_state(gate, :stop) end)
  end

  for {name, roles, target, proposal, expected} <- [
        {:retry, [:invoke, :blocker, :invoke], "export", "retry", :retry},
        {:queued, [:invoke, :queue_ack], "export", "queued", :queued},
        {:unidentified, [:interaction, :interaction, :interaction], nil, "retry", :unresolved}
      ] do
    test "automatic local completion with #{name} evidence" do
      events =
        for {role, n} <- Enum.with_index(unquote(roles)),
            do: event("e#{n}", role, unquote(target))

      answer = %{"relation" => unquote(proposal), "refs" => Enum.map(events, & &1.ref)}

      client =
        Inference.Client.new!(
          adapter: Inference.Adapters.Mock,
          model: "fixture",
          adapter_opts: [response_object: answer]
        )

      route = %Route{
        id: "fixture",
        account: "local",
        mode: :test,
        client: client,
        destination: "fixture",
        qualified?: true,
        structured?: true
      }

      {gate, session, native, offer} =
        setup_gate(%{interpret: %{route: route, destination: "fixture", model: "fixture"}})

      {:ok, token} = offer.()
      {:ok, lease, _} = Jarvis.open_source(gate, token)
      {:ok, ticket} = Jarvis.reserve_page(gate, lease, @specification)
      :ok = Jarvis.begin_read(gate, ticket)
      packet = %{events: events}

      assert {:ok, %{handle: handle, status: :volatile}} =
               Jarvis.observe_live(gate, ticket, 1, packet)

      :ok = Jarvis.release_page(gate, ticket)
      view = fn -> as_pid(session, fn -> Jarvis.live_view(gate, handle) end) end

      assert {:ok, %{relation: unquote(expected), completion: :unknown, model: status}} =
               Jarvis.TestEvents.after_event(gate, [:jarvis, :live, :settled], fn ->
                 case view.() do
                   {:ok, %{model: :pending}} -> :wait
                   result -> {:done, result}
                 end
               end)

      assert status == if(unquote(expected) == :unresolved, do: :unsupported, else: :accepted)
      assert :ok = as_pid(native, fn -> Jarvis.native_state(gate, :stop) end)
      assert {:error, :denied} = view.()
    end
  end
end
