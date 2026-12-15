defmodule Jarvis.Cognition.LabRequestTest do
  use ExUnit.Case, async: true
  alias Jarvis.Cognition.LabRequest

  test "allocate enough context without allocating the full advertised ceiling" do
    assert {:ok, 8192} = LabRequest.context_size(1000, 1000, 40_960)
    assert {:ok, 12_288} = LabRequest.context_size(4000, 1000, 40_960)
    assert {:ok, 40_960} = LabRequest.context_size(24_000, 11_840, 40_960)
    assert {:ok, 7000} = LabRequest.context_size(1000, 880, 7000)
  end

  test "admission preserves the evidence and output reservation" do
    assert {:error, :context_exceeded} = LabRequest.context_size(1000, 881, 7000)
    assert {:error, :context_exceeded} = LabRequest.context_size(24_000, 12_000, 40_960)
    assert {:error, :context_unavailable} = LabRequest.context_size(0, 0, nil)
    assert {:error, :context_unavailable} = LabRequest.context_size(-1, 0, 40_960)
  end

  test "provider diagnostics never retain arbitrary metadata or completion content" do
    secret = "PRIVATE_FIXTURE_CANARY"

    error = %{
      category: :provider_error,
      reason: :response_error,
      message: secret,
      metadata: %{
        provider_http_status: 503,
        provider_error: %{reason: :timeout, body: secret},
        prompt: secret
      }
    }

    assert %{
             status: :failed,
             kind: :provider_error,
             reason: :response_error,
             http_status: 503,
             exception: nil,
             check: :timeout
           } == LabRequest.provider_fields({:error, error})

    assert %{status: :ok} == LabRequest.provider_fields({:ok, %{text: secret}})

    assert %{status: :failed, reason: :unclassified} ==
             LabRequest.provider_fields({:error, secret})
  end
end
