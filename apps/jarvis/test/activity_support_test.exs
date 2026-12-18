defmodule Jarvis.Core.ActivitySupportTest do
  use ExUnit.Case, async: true
  alias Jarvis.Core.ActivitySupport
  alias Jarvis.Core.ActivitySupport.Event

  @context {"personal", "window-7", 3}
  defp event(ref, role) do
    %Event{
      ref: ref,
      context: @context,
      occurrence: ref,
      role: role,
      target: "action-B",
      basis: :observed
    }
  end

  test "two observed invocations separated by the identified blocker support only an inferred retry" do
    events = [event("e2", :invoke), event("e3", :blocker), event("e4", :invoke)]

    assert {:ok, %{relation: :retry, class: :inferred, refs: ~w(e2 e3 e4), completion: :unknown}} =
             ActivitySupport.check(:retry, ~w(e2 e3 e4), @context, events)

    assert {:error, _} = ActivitySupport.check(:retry, ~w(e4 e3 e2), @context, events)

    assert {:error, _} =
             ActivitySupport.check(:retry, ~w(e2 e3 e4), @context, Enum.reverse(events))

    ambiguous = Enum.map(events, &%{&1 | target: nil})

    assert {:error, :insufficient_evidence} =
             ActivitySupport.check(:retry, ~w(e2 e3 e4), @context, ambiguous)
  end

  test "a queue acknowledgement does not establish a retry or successful execution" do
    events = [event("a", :invoke), event("b", :queue_ack), event("c", :interaction)]

    assert {:ok, %{relation: :queued, completion: :unknown}} =
             ActivitySupport.check(:queued, ~w(a b), @context, events)

    assert {:error, _} = ActivitySupport.check(:retry, ~w(a b c), @context, events)
    assert {:error, _} = ActivitySupport.check(:verified, ~w(a b), @context, events)
  end

  test "a retained relation loses support on rebind, duplicate or a coverage gap" do
    first = event("a", :invoke)
    blocker = event("b", :blocker)
    last = event("c", :invoke)

    for bad <- [
          [first, blocker, %{last | occurrence: first.occurrence}],
          [first, blocker, event("x", :gap), last],
          [first, blocker, event("x", :queue_ack), last],
          [first, blocker, %{last | context: {"personal", "window-7", 4}}],
          [first, blocker, %{last | target: "different-control"}]
        ] do
      assert {:error, :insufficient_evidence} =
               ActivitySupport.check(:retry, ~w(a b c), @context, bad)
    end
  end
end
