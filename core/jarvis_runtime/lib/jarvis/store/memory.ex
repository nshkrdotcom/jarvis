defmodule Jarvis.Store.Memory do
  @moduledoc "Volatile deterministic store for simulation and unit tests; never claim restart durability."
  @behaviour Jarvis.Store
  @impl true
  def open(_), do: {:ok, Jarvis.Core.Ledger.new()}
  @impl true
  def load(data), do: {:ok, data}
  @impl true
  def save(%{"revision" => revision}, revision, data), do: {:ok, data}
  def save(_, _, _), do: {:error, :revision_conflict}
  @impl true
  def close(_), do: :ok
end
