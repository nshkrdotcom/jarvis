defmodule Jarvis.Host do
  @moduledoc """
  A host integration contract, not a transport or security sandbox.

  Trusted host code authenticates native peers, applies source minimization,
  owns adapter lifecycles and calls the public `Jarvis` API. Internal BEAM
  processes are not distinct security principals.

  `project_ids/1` and `source_ids/1` are startup configuration helpers for
  future host integrations. They are not dynamically invoked by V0.
  """
  @callback project_ids(config :: term()) :: [String.t()]
  @callback source_ids(config :: term()) :: [String.t()]
end
