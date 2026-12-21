# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class WebsitePipelineTest < Minitest::Test
  WORKFLOWS = File.expand_path("../.github/workflows", __dir__)
  SCRIPT = File.expand_path("../scripts/ci/website_pipeline.sh", __dir__)
  CLI = "a" * 40
  SITE = "b" * 40

  def test_required_check_rehearses_before_private_dispatch
    workflow = YAML.safe_load_file(File.join(WORKFLOWS, "opsd-release-integration.yml"))
    job = workflow.fetch("jobs").fetch("release-integration")
    assert_equal "release-integration / qualified", job.fetch("name")
    steps = job.fetch("steps")
    index = steps.index { |step| step["run"] == 'bash scripts/ci/website_pipeline.sh rehearse "$HEAD_SHA"' }
    assert_equal "${{ github.event.pull_request.head.sha }}", job.dig("env", "HEAD_SHA")
    assert_equal "${{ github.event.pull_request.base.sha }}", steps.fetch(index - 1).dig("with", "ref")
    refute steps[index].key?("if")
    refute steps[index]["continue-on-error"]
    assert_operator index, :<, steps.index { |step| step["id"] == "dispatch" }
  end

  def test_rehearsal_waits_for_exact_job_and_never_sends_release_tag
    result, calls = trigger(statuses: %w[pending running success])
    assert result
    assert_equal 1, calls.scan("trigger/pipeline").size
    assert_includes calls, "variables[OPSD_CLI_CANDIDATE_SHA]=#{CLI}"
    refute_includes calls, "OPSD_RELEASE_TAG"
    assert_includes calls, "/pipelines/42/jobs"
  end

  def test_publisher_requires_publication_job
    result, calls = trigger(mode: "publish", ref: "v0.5.0", job: "build:release-docs")
    assert result
    assert_includes calls, "variables[OPSD_RELEASE_TAG]=v0.5.0"
    refute_includes calls, "OPSD_CLI_CANDIDATE_SHA"
    refute trigger(mode: "publish", ref: "v0.5.0").first
  end

  def test_pipeline_and_job_must_both_pass
    %w[failed canceled skipped manual].each do |status|
      refute trigger(statuses: [status]).first, status
    end
    refute trigger(job: "build:release-docs").first
    refute trigger(job_status: "skipped").first
    refute trigger(job_sha: CLI).first
    refute trigger(pipeline_id: 43).first
    refute trigger(statuses: []).first
    refute trigger(statuses: ["running"] * 80).first
  end

  def test_read_access_is_required_before_publication
    result, calls = trigger(mode: "publish", ref: "v0.5.0", read_token: "expired")
    refute result
    assert_includes calls, "pipelines?per_page=1"
    refute_includes calls, "trigger/pipeline"
  end

  def test_bad_inputs_never_send_a_request
    [{ ref: "main" }, { mode: "publish", ref: "v0.5.0-rc" }, { read_token: "" }].each do |args|
      result, calls = trigger(**args)
      refute result
      assert_empty calls
    end
  end

  private

  def trigger(mode: "rehearse", ref: CLI, statuses: ["success"], job: "verify:release-rehearsal",
              job_status: "success", job_sha: SITE, pipeline_id: 42, read_token: "read-only")
    skip "Install jq to exercise the GitLab workflow" if !ENV["CI"] && !system("command -v jq >/dev/null")

    Dir.mktmpdir("website-ci") do |dir|
      pipeline = { id: 42, sha: SITE, ref: "main", source: "trigger" }
      jobs = [{ id: 99, pipeline: { id: pipeline_id }, commit: { id: job_sha }, name: job, status: job_status }]
      responses = [[], pipeline, *statuses.map { |status| pipeline.merge(status: status) }, jobs]
      responses.each_with_index { |data, i| File.write("#{dir}/#{i}", JSON.generate(data)) }
      File.write("#{dir}/calls", "")
      File.write("#{dir}/curl", <<~'SH')
        #!/bin/sh
        index=$(wc -l < calls | tr -d ' ')
        echo "$*" >> calls
        case "$*" in
          *trigger/pipeline) [ "$index" = 1 ] || exit 1 ;;
          *"PRIVATE-TOKEN: read-only"*) ;;
          *) exit 22 ;;
        esac
        cat "$index"
      SH
      File.write("#{dir}/sleep", "#!/bin/sh\nexit 0\n")
      File.chmod(0o755, "#{dir}/curl", "#{dir}/sleep")
      env = { "PATH" => "#{dir}:#{ENV.fetch("PATH")}", "GITHUB_STEP_SUMMARY" => "#{dir}/summary",
              "GITLAB_PROJECT_ID" => "123", "GITLAB_TRIGGER_TOKEN" => "trigger-only", "GITLAB_READ_TOKEN" => read_token }
      out, status = Open3.capture2e(env, "bash", SCRIPT, mode, ref, chdir: dir)
      refute_match(/trigger-only|read-only/, out)
      [status.success?, File.read("#{dir}/calls")]
    end
  end
end
