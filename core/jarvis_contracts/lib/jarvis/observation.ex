defmodule Jarvis.Observation do
  @moduledoc """
  A minimized, platform-neutral observation, submitted by an enrolled host adapter.

  `generation` is issued by the runtime at connection time. `sequence` starts
  at one for each generation. Observations contain no raw input. Explicitly granted work samples may contain bounded resource text.
  """
  alias Jarvis.Contract

  @enforce_keys [:source_id, :generation, :sequence, :kind, :data]
  defstruct @enforce_keys

  @type kind ::
          :session
          | :workspace
          | :activity
          | :heartbeat
          | :resource
          | :application
          | :work_sample
          | :project_status
          | :checkout_commit
          | :checkout_backfill
          | :checkout_older
          | :checkout_manifest
          | :checkout_investigation
          | :checkout_verification
          | :checkout_reconcile
  @type t :: %__MODULE__{
          source_id: String.t(),
          generation: String.t(),
          sequence: pos_integer(),
          kind: kind(),
          data: map()
        }

  @spec validate(term()) :: :ok | {:error, atom()}
  def validate(%__MODULE__{} = observation) do
    if Contract.id?(observation.source_id) and Contract.id?(observation.generation) and
         Contract.sequence?(observation.sequence) and
         valid_data?(observation.kind, observation.data) do
      :ok
    else
      {:error, :invalid_observation}
    end
  end

  def validate(_), do: {:error, :invalid_observation}

  def application?(value), do: value in ~w(code notepad devenv)

  def work_sample?(sample) do
    work_representation?(sample) and Contract.id?(sample["resource_id"]) and
      Contract.text?(sample["label"], 128) and
      Contract.text?(
        sample["text"],
        if(Map.has_key?(sample, "representation"), do: 4096, else: 2048)
      ) and
      sample["revision"] == Base.encode16(:crypto.hash(:sha256, sample["text"]), case: :lower) and
      valid_scan?(sample["scan"])
  end

  # Legacy exact-file records remain valid. Checkout evidence has no measured
  # application identity; it explicitly describes the acquired representation.
  def revision?(value),
    do: is_binary(value) and Regex.match?(~r/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/, value)

  defp work_representation?(%{"representation" => "git_commit"} = sample) do
    base = Map.drop(sample, ~w(commit parent coverage))

    work_representation?(Map.put(base, "representation", "git_diff")) and
      revision?(sample["commit"]) and
      (is_nil(sample["parent"]) or revision?(sample["parent"])) and
      valid_coverage?(sample["coverage"]) and
      (not Map.has_key?(sample["coverage"], "offset") or
         sample["complete"] == not sample["coverage"]["partial"])
  end

  defp work_representation?(%{"representation" => "verification"} = sample) do
    base = Map.drop(sample, ~w(commit check outcome run_id))

    work_representation?(Map.put(base, "representation", "git_status")) and
      revision?(sample["commit"]) and
      sample["check"] in ~w(jarvis_release_quality menu_nook_product_qualification) and
      sample["outcome"] in ~w(passed failed) and Contract.id?(sample["run_id"]) and
      sample["complete"] == true
  end

  defp work_representation?(%{"representation" => "git_context"} = sample) do
    base = Map.drop(sample, ~w(anchor_id request_id commit offset total_bytes))

    valid_patch?(base, sample) and sample["total_bytes"] in 1..262_144 and
      is_binary(sample["text"]) and byte_size(sample["text"]) > 0 and
      sample["offset"] + byte_size(sample["text"]) <= sample["total_bytes"] and
      sample["complete"] ==
        (sample["offset"] == 0 and byte_size(sample["text"]) == sample["total_bytes"])
  end

  defp work_representation?(sample) do
    (Contract.keys?(sample, ~w(application resource_id label revision text scan)) and
       application?(sample["application"])) or
      (valid_sample_fields?(sample) and
         Regex.match?(~r/\A[0-9a-f]{64}\z/, sample["content_sha256"]) and
         (not sample["complete"] or sample["content_sha256"] == sample["revision"]))
  end

  # Legacy single-sample records remain valid. Paged coverage counts only
  # this page's inclusions/withholdings, not paths not yet examined.
  defp valid_coverage?(%{"offset" => _} = coverage) do
    valid_coverage_fields?(coverage) and
      is_boolean(coverage["partial"]) and
      (coverage["partial"] or
         (coverage["offset"] == 0 and coverage["remaining"] == 0 and coverage["withheld"] == 0))
  end

  defp valid_coverage?(coverage) do
    Contract.keys?(coverage, ~w(paths included withheld partial)) and
      coverage_counts?(coverage, ~w(paths included withheld)) and
      coverage["included"] + coverage["withheld"] == coverage["paths"] and
      is_boolean(coverage["partial"])
  end

  defp coverage_counts?(coverage, keys) do
    Enum.all?(keys, fn key ->
      is_integer(coverage[key]) and coverage[key] in 0..1_000_000
    end)
  end

  defp valid_scan?(facts) do
    Contract.keys?(facts, ~w(branch staged modified untracked conflicted)) and
      (is_nil(facts["branch"]) or Contract.text?(facts["branch"], 256)) and
      Enum.all?(~w(staged modified untracked conflicted), fn key ->
        is_integer(facts[key]) and facts[key] in 0..1_000_000
      end)
  end

  defp valid_data?(:session, data) do
    Contract.keys?(data, [:state]) and data.state in [:active, :idle, :locked, :unknown]
  end

  defp valid_data?(:workspace, data) do
    Contract.keys?(data, [:project_id]) and
      (is_nil(data.project_id) or Contract.id?(data.project_id))
  end

  defp valid_data?(:activity, data) do
    Contract.keys?(data, [:engaged]) and is_boolean(data.engaged)
  end

  defp valid_data?(:resource, data) do
    Contract.keys?(data, [:project_id, :resource_id, :revision]) and
      Contract.id?(data.project_id) and
      ((is_nil(data.resource_id) and is_nil(data.revision)) or
         (Contract.id?(data.resource_id) and Contract.sequence?(data.revision)))
  end

  defp valid_data?(:application, data) do
    Contract.keys?(data, [:project_id, :application]) and
      Contract.id?(data.project_id) and
      (is_nil(data.application) or application?(data.application))
  end

  defp valid_data?(:work_sample, data) do
    Contract.keys?(data, [:project_id, :sample]) and
      Contract.id?(data.project_id) and work_sample?(data.sample) and
      data.sample["representation"] not in ["git_commit", "git_context", "verification"]
  end

  defp valid_data?(:checkout_commit, data) do
    Contract.keys?(data, [:project_id, :sample, :previous]) and
      Contract.id?(data.project_id) and work_sample?(data.sample) and
      data.sample["representation"] == "git_commit" and
      (is_nil(data.previous) or revision?(data.previous)) and
      (is_nil(data.previous) or data.sample["parent"] == data.previous) and
      data.sample["commit"] != data.previous
  end

  # A previously retained immutable revision, repaired without moving HEAD.
  defp valid_data?(:checkout_backfill, data) do
    Contract.keys?(data, [:project_id, :sample, :previous]) and
      Contract.id?(data.project_id) and work_sample?(data.sample) and
      data.sample["representation"] == "git_commit" and
      Map.has_key?(data.sample["coverage"], "offset") and revision?(data.previous)
  end

  defp valid_data?(:checkout_verification, data) do
    Contract.keys?(data, [:project_id, :sample]) and Contract.id?(data.project_id) and
      work_sample?(data.sample) and data.sample["representation"] == "verification"
  end

  defp valid_data?(:checkout_investigation, data),
    do: Jarvis.Core.WorldModel.Investigation.observation?(data)

  defp valid_data?(:checkout_manifest, data),
    do: Jarvis.Core.WorldModel.CheckoutWorkspace.manifest?(data)

  defp valid_data?(:checkout_older, data) do
    Contract.keys?(data, [:project_id, :sample, :previous, :child]) and
      Contract.id?(data.project_id) and work_sample?(data.sample) and
      data.sample["representation"] == "git_commit" and
      Map.has_key?(data.sample["coverage"], "offset") and
      revision?(data.previous) and revision?(data.child) and data.child != data.sample["commit"]
  end

  # A trusted checkout producer has independently observed a different
  # first-parent chain. This records a retained common base, not new content.
  defp valid_data?(:checkout_reconcile, data) do
    Contract.keys?(data, [:project_id, :previous, :base, :head]) and
      Contract.id?(data.project_id) and
      Enum.all?([data.previous, data.base, data.head], &revision?/1) and
      data.previous != data.base and data.previous != data.head
  end

  defp valid_data?(:project_status, data) do
    Contract.keys?(data, [:project_id, :facts]) and Contract.id?(data.project_id) and
      valid_scan?(data.facts)
  end

  defp valid_data?(:heartbeat, data), do: Contract.keys?(data, [])

  defp valid_data?(_, _), do: false

  defp valid_patch?(base, sample) do
    work_representation?(Map.put(base, "representation", "git_diff")) and
      Contract.id?(sample["anchor_id"]) and Contract.id?(sample["request_id"]) and
      (is_nil(sample["commit"]) or revision?(sample["commit"])) and
      is_integer(sample["offset"]) and sample["offset"] >= 0 and
      is_integer(sample["total_bytes"])
  end

  defp valid_sample_fields?(sample) do
    Contract.keys?(
      sample,
      ~w(application resource_id label revision text scan representation complete content_sha256)
    ) and
      is_nil(sample["application"]) and
      sample["representation"] in ~w(git_diff file_excerpt git_status) and
      is_boolean(sample["complete"]) and
      is_binary(sample["content_sha256"])
  end

  defp valid_coverage_fields?(coverage) do
    Contract.keys?(coverage, ~w(paths included withheld partial offset examined remaining)) and
      coverage_counts?(coverage, ~w(paths included withheld offset examined remaining)) and
      coverage["included"] + coverage["withheld"] == coverage["examined"] and
      coverage["offset"] + coverage["examined"] + coverage["remaining"] == coverage["paths"] and
      (coverage["examined"] > 0 or coverage["paths"] == 0)
  end
end
