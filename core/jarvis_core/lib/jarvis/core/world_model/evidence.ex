defmodule Jarvis.Core.WorldModel.Evidence do
  @moduledoc """
  Content-bound references to minimized, accepted records, not a raw event log.
  A changed record produces a new reference. References are scoped to a profile's
  projection; they do not guarantee that the underlying record will be retained.
  """
  alias Jarvis.Contract

  @doc false
  def new(kind, project, record_id, at, data) do
    record = %{
      "kind" => kind,
      "project_id" => project,
      "record_id" => record_id,
      "observed_at_ms" => at,
      "data" => data
    }

    Map.put(record, "id", Contract.digest(record))
  end
end
