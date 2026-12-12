defmodule Jarvis.Journal.Migrations.CreateWorkQueue do
  use Ecto.Migration
  def up, do: Oban.Migration.up()
  def down, do: raise("A private journal is never downgraded")
end
