defmodule Jarvis.Host do
  @moduledoc "Trusted application integration; the host owns authentication, consent, native transport and private path enrollment."
  @callback project_ids(config :: term()) :: [String.t()]
  @callback source_ids(config :: term()) :: [String.t()]

  @doc "Resolve host-owned enrollment to portable startup options before starting an instance."
  def options(module, config, options \\ []) when is_atom(module) and is_list(options) do
    projects = module.project_ids(config)
    sources = module.source_ids(config)
    opts = Keyword.merge(options, projects: projects, sources: sources)

    case Jarvis.Core.World.new(opts) do
      {:ok, _} -> {:ok, opts}
      error -> error
    end
  rescue
    _ -> {:error, :invalid_host_configuration}
  end
end
