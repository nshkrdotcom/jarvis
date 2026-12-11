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

  test "a visual finding carries its actual frame and loses support on rebind, duplicate or a coverage gap" do
    first = event("a", :invoke)
    frame = event("f", :frame)
    blocker = %{event("b", :blocker) | basis: {:vision, "f"}, occurrence: frame.occurrence}
    last = event("c", :invoke)
    events = [first, frame, blocker, last]

    assert {:ok, %{frame_refs: ["f"], class: :inferred}} =
             ActivitySupport.check(:retry, ~w(a b c), @context, events)

    for bad <- [
          [first, blocker, frame, last],
          [first, %{frame | context: {"personal", "window-8", 3}}, blocker, last],
          [first, frame, %{blocker | occurrence: "other-frame"}, last],
          [first, frame, blocker, %{last | occurrence: first.occurrence}],
          [first, frame, blocker, event("x", :gap), last],
          [first, frame, blocker, event("x", :queue_ack), last],
          [first, frame, blocker, %{last | context: {"personal", "window-7", 4}}],
          [first, frame, blocker, %{last | target: "different-control"}]
        ] do
      assert {:error, :insufficient_evidence} =
               ActivitySupport.check(:retry, ~w(a b c), @context, bad)
    end
  end
end
