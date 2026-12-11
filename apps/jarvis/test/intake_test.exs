defmodule Jarvis.IntakeTest do
  use ExUnit.Case, async: true
  alias Jarvis.Intake

  test "the fifth reader is held before I/O and pause retains each outstanding copy" do
    leases = for _ <- 1..5, do: make_ref()
    receiver = start_supervised!({Task, fn -> Process.sleep(:infinity) end})

    {tokens, full} =
      Enum.map_reduce(Enum.take(leases, 4), %Intake{}, fn lease, acc ->
        {:ok, token, acc} = Intake.reserve(acc, lease, self(), 131_072, 131_072, 10, 0)
        {:ok, acc} = Intake.begin_read(acc, token, self(), 0)
        {token, acc}
      end)

    assert Intake.usage(full) == %{pages: 4, wire: 524_288, decoded: 524_288}
    assert {:error, :busy, ^full} = Intake.reserve(full, List.last(leases), self(), 1, 1, 10, 0)
    token = hd(tokens)
    {:ok, forwarded} = Intake.attach_consumer(full, token, self(), receiver, 1)
    paused = Intake.invalidate(forwarded, hd(leases))
    held = Intake.release(paused, token, self())
    assert Intake.usage(held).pages == 4
    assert Intake.release(held, token, self()) == held
    settled = Intake.owner_down(held, receiver)
    assert Intake.usage(settled).pages == 3

    assert {:ok, _, reopened} =
             Intake.reserve(settled, make_ref(), self(), 131_072, 131_072, 15, 11)

    assert Intake.release(reopened, token, receiver) == reopened
  end

  test "the byte budget can bind before the slot limit, and an expired unused ticket releases credit" do
    {:ok, _, s} = Intake.reserve(%Intake{}, make_ref(), self(), 262_144, 262_144, 5, 0)
    {:ok, t, s} = Intake.reserve(s, make_ref(), self(), 262_144, 262_144, 5, 0)
    assert {:error, :busy, ^s} = Intake.reserve(s, make_ref(), self(), 1, 0, 5, 0)
    assert {:error, :expired, expired} = Intake.begin_read(s, t, self(), 5)
    assert Intake.usage(expired).pages == 0
  end

  test "lease replacement fences handoff without refunding the active reader" do
    lease = make_ref()
    receiver = start_supervised!({Task, fn -> Process.sleep(:infinity) end})
    {:ok, t, s} = Intake.reserve(%Intake{}, lease, self(), 16, 8, 5, 0)
    assert {:error, :busy, ^s} = Intake.reserve(s, lease, self(), 1, 1, 5, 0)
    assert {:error, :stale_ticket, ^s} = Intake.begin_read(s, t, receiver, 0)
    {:ok, s} = Intake.begin_read(s, t, self(), 0)
    closed = Intake.invalidate(s, lease)

    assert {:error, :stale_ticket, ^closed} =
             Intake.attach_consumer(closed, t, self(), receiver, 1)

    assert Intake.usage(Intake.expire(closed, 99)).wire == 16
    assert Intake.usage(Intake.owner_down(closed, self())).pages == 0
  end
end
