defmodule Jarvis.Store do
  @moduledoc "Single-owner persistence contract. save/3 must atomically compare the prior revision and commit all records or none."
  @callback open(term()) :: {:ok, term()} | {:error, term()}
  @callback load(term()) :: {:ok, map()} | {:error, term()}
  @callback save(term(), non_neg_integer(), map()) :: {:ok, term()} | {:error, term()}
  @callback close(term()) :: :ok | {:error, term()}
end
