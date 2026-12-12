defmodule Jarvis.Journal.Migrations.CreateJournal do
  use Ecto.Migration
  @external_resource Path.join(__DIR__, "journal.sql")
  @statements File.read!(@external_resource) |> String.split("\n-- statement\n", trim: true)

  def up do
    for statement <- @statements, do: execute(statement)
  end

  def down, do: raise("A private journal is never downgraded")
end
