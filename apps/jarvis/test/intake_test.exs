defmodule Jarvis.IntakeTest do
  use ExUnit.Case, async: true
  alias Jarvis.Intake

  defp request(state, lease, wire, decoded, now) do
    Intake.request(state, lease, lease, {self(), lease}, self(), wire, decoded, now)
  end

  defp grant(state, leases, now) do
    Intake.dispatch(state, Map.new(leases, &{&1, {self(), &1}}), now)
  end

  defp reserve(state, lease, wire, decoded, now) do
    {:ok, pending} = request(state, lease, wire, decoded, now)
    {next, [{{_, ^lease}, {:ok, token}}]} = grant(pending, [lease], now)
    {token, next}
  end

  test "the fifth reader is held before I/O and pause retains each outstanding copy" do
    leases = for _ <- 1..5, do: make_ref()
    receiver = start_supervised!({Agent, fn -> :receiver end})

    {tokens, full} =
      Enum.map_reduce(Enum.take(leases, 4), %Intake{}, fn lease, acc ->
        {token, acc} = reserve(acc, lease, 131_072, 131_072, 0)
        {:ok, acc} = Intake.begin_read(acc, token, self(), 0)
        {token, acc}
      end)

    assert Intake.usage(full) == %{pages: 4, wire: 524_288, decoded: 524_288}
    waiting = List.last(leases)
    assert {:ok, queued} = request(full, waiting, 1, 1, 0)
    assert {^queued, []} = grant(queued, leases, 1)
    assert {:error, :busy} = request(queued, waiting, 1, 1, 1)
    assert {^full, [{{_, ^waiting}, {:error, :stale_epoch}}]} = grant(queued, [], 2)
    token = hd(tokens)
    {:ok, forwarded} = Intake.attach_consumer(full, token, self(), receiver, 1)
    paused = Intake.invalidate(forwarded, hd(leases))
    held = Intake.release(paused, token, self())
    assert Intake.usage(held).pages == 4
    assert Intake.release(held, token, self()) == held
    settled = Intake.owner_down(held, receiver)
    assert Intake.usage(settled).pages == 3

    {_, reopened} = reserve(settled, make_ref(), 131_072, 131_072, 11)

    assert Intake.release(reopened, token, receiver) == reopened
  end

  test "oldest eligible waiter wins and deadline expiry cannot consume fresh credit" do
    {first, s} = reserve(%Intake{}, make_ref(), 262_144, 262_144, 0)
    {second, s} = reserve(s, make_ref(), 262_144, 262_144, 0)
    [a, b, c] = leases = for _ <- 1..3, do: make_ref()
    {:ok, s} = request(s, a, 262_144, 262_144, 0)
    {:ok, s} = request(s, b, 262_144, 262_144, 10)
    {:ok, s} = request(s, c, 262_144, 262_144, 20)
    assert {^s, []} = grant(s, leases, 900)
    assert {next, [{{_, ^a}, {:ok, _}}]} = grant(Intake.release(s, first, self()), leases, 950)

    assert {done, [{{_, ^b}, {:error, :busy}}, {{_, ^c}, {:ok, _}}]} =
             grant(Intake.release(next, second, self()), leases, 1010)

    assert done.waiters == []
    assert Intake.usage(done).pages == 2
  end

  test "byte pressure permits smaller pages and preserves the older request until expiry frees space" do
    {first, s} = reserve(%Intake{}, make_ref(), 262_144, 262_144, 0)
    {_, s} = reserve(s, make_ref(), 1, 0, 1)
    [a, b] = leases = [make_ref(), make_ref()]
    {:ok, s} = request(s, a, 262_144, 262_144, 4_500)
    {:ok, s} = request(s, b, 1, 0, 4_510)
    assert {next, [{{_, ^b}, {:ok, _}}]} = grant(s, leases, 4_520)
    assert {:error, :expired, expired} = Intake.begin_read(next, first, self(), 5_000)
    assert {done, [{{_, ^a}, {:ok, ticket}}]} = grant(expired, leases, 5_000)
    assert {:ok, _} = Intake.begin_read(done, ticket, self(), 9_999)
    assert Intake.usage(Intake.expire(done, 10_000)).pages == 0
  end

  test "lease replacement fences handoff without refunding the active reader" do
    lease = make_ref()
    receiver = start_supervised!({Agent, fn -> :receiver end})
    {t, s} = reserve(%Intake{}, lease, 16, 8, 0)
    assert {:error, :busy} = request(s, lease, 1, 1, 0)
    assert {:error, :stale_ticket, ^s} = Intake.begin_read(s, t, receiver, 0)
    {:ok, s} = Intake.begin_read(s, t, self(), 0)
    closed = Intake.invalidate(s, lease)

    assert {:error, :stale_ticket, ^closed} =
             Intake.attach_consumer(closed, t, self(), receiver, 1)

    assert Intake.usage(Intake.expire(closed, 9_999)).wire == 16
    assert Intake.usage(Intake.owner_down(closed, self())).pages == 0
  end

  test "an expired in-flight raw request holds credit through lease revocation" do
    lease = make_ref()
    input = start_supervised!({Agent, fn -> nil end})

    {:ok, pending} =
      Intake.request(%Intake{}, lease, lease, {self(), lease}, input, 524_288, 131_072, 0)

    {s, [{{_, ^lease}, {:ok, ticket}}]} = grant(pending, [lease], 0)
    assert {:error, :stale_ticket, ^s} = Intake.begin_read(s, ticket, self(), 0)
    assert {:ok, s} = Intake.begin_read(s, ticket, input, 0)
    assert Intake.expire(s, 5_001) == s
    closed = s |> Intake.invalidate(lease) |> Intake.release(ticket, self())
    assert Intake.usage(closed) == %{pages: 1, wire: 524_288, decoded: 131_072}
    other = make_ref()
    {:ok, waiting} = request(closed, other, 524_288, 131_072, 5_001)
    assert {^waiting, []} = grant(waiting, [other], 5_002)
    {next, [{{_, ^other}, {:ok, _}}]} = grant(Intake.owner_down(waiting, input), [other], 5_003)
    assert Intake.usage(next).pages == 1
  end
end
