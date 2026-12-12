defmodule Jarvis.Journal.SQL do
  @moduledoc "Named relational operations on the selected Ecto repository."
  alias Jarvis.Journal.Repo
  @external_resource Path.join(__DIR__, "queries.sql")
  @queries File.read!(@external_resource)
           |> String.split("-- ", trim: true)
           |> Map.new(fn section ->
             [name, sql] = String.split(section, "\n", parts: 2)
             {String.trim(name), sql}
           end)

  def part(db, scope, id, key, media, fidelity, bytes, extent \\ nil) do
    write(db, "part", [
      scope,
      id,
      key,
      media,
      fidelity,
      :crypto.hash(:sha256, bytes),
      bytes,
      if(is_nil(extent), do: nil, else: JSON.encode!(extent))
    ])
  end

  def transaction(db, run), do: transact(db, run, :immediate)
  def snapshot(db, run), do: transact(db, run, :deferred)

  defp transact(db, run, mode) do
    Repo.on(db, fn ->
      Repo.transaction(
        fn ->
          try do
            run.()
          catch
            {:journal, reason} -> Repo.rollback(reason)
          end
        end,
        mode: mode,
        log: false,
        timeout: 10_000
      )
    end)
  rescue
    error -> {:error, safe_reason(error)}
  catch
    :exit, _ -> {:error, :storage}
  end

  def fail(reason), do: throw({:journal, reason})

  def write(db, name, args) do
    case execute(db, name, args) do
      %{rows: rows, num_rows: 1} when rows in [nil, []] -> :ok
      _ -> fail(:write_conflict)
    end
  end

  def statement!(name), do: Map.fetch!(@queries, name)

  def query(db, name, args), do: execute(db, name, args).rows || []

  defp execute(db, name, args) do
    Repo.on(db, fn ->
      case Repo.query(statement!(name), args,
             log: false,
             timeout: 10_000
           ) do
        {:ok, result} -> result
        {:error, error} -> fail(safe_reason(error))
      end
    end)
  end

  defp safe_reason(error) do
    message = Exception.message(error) |> String.downcase()

    if String.contains?(message, [
         "database is locked",
         "database is busy",
         "sqlite_busy",
         "sqlite_locked",
         "connection not available"
       ]), do: :busy, else: :storage
  end
end
