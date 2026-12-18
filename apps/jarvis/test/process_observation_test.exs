defmodule Jarvis.ProcessObservationTest do
  use ExUnit.Case, async: true
  alias Jarvis.Journal.ProcessObservation

  defp entry(id, time, op, values \\ %{}) do
    %{
      id: id,
      time: time,
      fields:
        Map.merge(
          %{
            "operation" => op,
            "platform" => "windows",
            "pid" => 42,
            "image" => "image",
            "session" => "host",
            "execution" => "guid"
          },
          values
        )
    }
  end

  test "Windows audit status requires a unique retained execution lifetime" do
    start = entry("start", 1_000_000, "start")
    ending = entry("stop", 4_000_000, "terminate")
    audit = entry("audit", 4_000_050, "exit_status", %{"exit_code" => 37, "execution" => nil})
    assert {:ok, ^audit} = ProcessObservation.correlate(start, ending, [audit, ending])
    assert :unknown == ProcessObservation.correlate(start, ending, [ending])

    assert :unknown ==
             ProcessObservation.correlate(start, ending, [ending, audit, %{audit | id: "another"}])

    other = entry("reused", 4_000_100, "start", %{"execution" => "different"})
    assert :unknown == ProcessObservation.correlate(start, ending, [ending, audit, other])

    assert :unknown ==
             ProcessObservation.correlate(start, ending, [
               ending,
               put_in(audit.fields["session"], "other")
             ])

    assert :unknown ==
             ProcessObservation.correlate(start, ending, [ending, %{audit | time: 500_000}])
  end
end
