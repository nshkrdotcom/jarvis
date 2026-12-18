defmodule Jarvis.Cognition.ModelIdentityTest do
  use ExUnit.Case, async: true
  alias Jarvis.Cognition.ModelIdentity

  test "a bounded local model context ceiling is required and remote metadata cannot qualify" do
    assert {:ok, 40_960} =
             ModelIdentity.metadata_limit(%{"model_info" => %{"qwen3.context_length" => 40_960}})

    assert {:ok, 65_536} =
             ModelIdentity.metadata_limit(%{
               "model_info" => %{"a.context_length" => 98_304, "b.context_length" => 65_536}
             })

    for info <- [%{}, %{"qwen3.context_length" => 0}, %{"qwen3.context_length" => "40960"}] do
      assert {:error, :context_length_missing} =
               ModelIdentity.metadata_limit(%{"model_info" => info})
    end

    assert {:error, :context_remote_model} =
             ModelIdentity.metadata_limit(%{
               "model_info" => %{"qwen3.context_length" => 40_960},
               "remote_host" => "remote"
             })

    assert {:error, :context_unavailable} =
             ModelIdentity.context_limit(%{
               mode: :local,
               destination: "http://example.invalid:11434",
               client: %{model: "fixture", adapter: Inference.Adapters.Ollixir}
             })
  end
end
