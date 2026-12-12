defmodule Jarvis.Journal.Repo do
  @moduledoc "An explicitly selected, profile-local SQLite repository."
  use Ecto.Repo, otp_app: :jarvis, adapter: Ecto.Adapters.SQLite3

  def on(repo, fun) when is_pid(repo) and is_function(fun, 0) do
    previous = put_dynamic_repo(repo)

    try do
      fun.()
    after
      put_dynamic_repo(previous)
    end
  end
end
