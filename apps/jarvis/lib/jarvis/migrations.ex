defmodule Jarvis.Journal.Migrations.CreateJournal do
  @moduledoc false
  use Ecto.Migration
  @external_resource Path.expand("../../priv/repo/migrations/journal.sql", __DIR__)
  @statements File.read!(@external_resource)
              |> String.split(~r/\r?\n-- statement\r?\n/, trim: true)

  def up do
    for statement <- @statements, do: execute(statement)
  end

  def down, do: raise("A private journal is never downgraded")
end

defmodule Jarvis.Journal.Migrations.CreateWorkQueue do
  @moduledoc false
  use Ecto.Migration
  def up, do: Oban.Migration.up()
  def down, do: raise("A private journal is never downgraded")
end
