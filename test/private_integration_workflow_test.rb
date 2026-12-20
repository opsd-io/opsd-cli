# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class PrivateIntegrationWorkflowTest < Minitest::Test
  WORKFLOW = YAML.load_file(File.expand_path("../.github/workflows/opsd-private-integration.yml", __dir__))
  JOB = WORKFLOW.dig("jobs", "integration")
  RESOLVE, DISPATCH = JOB.fetch("steps").filter_map { |step| step["run"] }

  def test_manual_defaults_and_credentials
    inputs = WORKFLOW.dig(true, "workflow_dispatch", "inputs")
    %w[cli-ref modules-ref integration-tests-ref].each do |key|
      assert_equal "main", inputs.fetch(key).fetch("default")
    end
    assert_includes JOB.fetch("if"), "refs/heads/main"
    refute_includes JOB.to_s, "DIGITALOCEAN_TOKEN"
    refute_includes JOB.to_s, "actions/checkout"
  end

  def test_pins_only_revisions_in_main_history
    Dir.mktmpdir do |dir|
      file = File.join(dir, "outputs")
      sha = "a" * 40
      env = { "GITHUB_OUTPUT" => file, "CLI_REF" => "main", "MODULES_REF" => "v0.3.0", "TESTS_REF" => sha, "SHA" => sha }
      mock = <<~'SH'
        gh() {
          case "$2" in
            repos/opsd-io/*/commits/*) echo "$SHA" ;;
            repos/opsd-io/*/compare/*...main) echo "${BASE:-$SHA}" ;;
            *) exit 2 ;;
          esac
        }
      SH
      output, status = Open3.capture2e(env, "bash", "-c", mock + RESOLVE)
      assert status.success?, output
      assert_equal ["cli=#{sha}", "modules=#{sha}", "tests=#{sha}"], File.readlines(file, chomp: true)
      [{ "CLI_REF" => "untrusted/ref" }, { "BASE" => "b" * 40 }].each do |bad|
        _, status = Open3.capture2e(env.merge(bad), "bash", "-c", mock + RESOLVE)
        refute status.success?
      end
    end
  end

  def test_dispatches_exactly_once_and_propagates_private_result
    mock = <<~'SH'
      gh() {
        if [[ "$2" == --method ]]; then
          echo dispatch >&2
          [[ "$*" == *"/workflows/opsd-full-integration.yml/dispatches -f ref=main"* &&
             "$*" == *"inputs[cli-ref]=$CLI_SHA"* && "$*" == *"inputs[modules-ref]=$MODULES_SHA"* &&
             "$*" == *"inputs[integration-tests-ref]=$TESTS_SHA"* ]] || exit 2
          echo "$ID"
        else
          [[ "$2" == repos/opsd-io/private-workflows/actions/runs/42 ]] || exit 2
          echo poll >&2
          echo "$RESULT"
        fi
      }
    SH
    env = { "CLI_SHA" => "a" * 40, "MODULES_SHA" => "b" * 40, "TESTS_SHA" => "c" * 40 }
    [["42", "success", true], ["42", "failure", false], ["42", "cancelled", false], ["null", "success", false]].each do |id, result, ok|
      output, status = Open3.capture2e(env.merge("ID" => id, "RESULT" => result), "bash", "-c", mock + DISPATCH)
      assert_equal ok, status.success?, output
      assert_equal 1, output.lines.count("dispatch\n")
      assert_equal id == "42" ? 1 : 0, output.lines.count("poll\n")
    end
  end
end
