# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "opsd/manifest_operations"
require_relative "support/cli_workspace"

class ManifestOperationsTest < Minitest::Test
  include CliWorkspace
  ROOT = File.expand_path("..", __dir__)

  def setup
    @root = Pathname(Dir.mktmpdir)
    write_workspace_fixtures(@root)
    @source = @root.join("environment.yaml")
    @source.write(File.read(File.join(ROOT, "examples/kubernetes-environment.yaml")))
    @operations = OPSd::ManifestOperations.new(app_root: ROOT, workspace_root: @root,
                                                provider: "digitalocean", env: { "OPSD_MODULES_OFFLINE" => "1" })
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_operations_accept_explicit_inputs_and_return_results
    assert_equal "kubernetes", @operations.validate(manifest_path: @source).family
    2.times do |i|
      output = @root.join("output-#{i}")
      result = Time.stub(:now, Time.utc(2026, 1, i + 1)) do
        @operations.render(manifest_path: @source, output_dir: output)
      end
      assert_equal "kubernetes-foundation", result.scenario_id
      assert_equal @root.join("opsd.lock.yaml"), result.lock_path
      assert result.lock_path.file?
      assert_equal [[], false], OPSd::ManagedOutput.new(output).compare(source: @source)
    end
    first = OPSd::ManagedOutput.new(@root.join("output-0"))
    assert_equal [[], false], first.compare(source: @source)
    lock = @root.join("opsd.lock.yaml")
    data = YAML.load_file(lock)
    data["provider_modules"]["commit"] = "b" * 40
    lock.write(YAML.dump(data))
    assert_equal [[%w[input lock]], true], first.compare(source: @source)
  end

  def test_failures_raise_without_publishing_or_changing_a_lock
    output = @root.join("output")
    error = assert_raises(RuntimeError) { @operations.render(manifest_path: @source, output_dir: output, include_platform: true) }
    assert_includes error.message, "pinned opsd.lock.yaml"
    assert_raises(RuntimeError) { @operations.validate(manifest_path: @source, offline: true) }
    OPSd::KubernetesLayerRenderer.stub(:new, ->(**) { raise "late failure" }) do
      error = assert_raises(RuntimeError) { @operations.render(manifest_path: @source, output_dir: output) }
      assert_equal "late failure", error.message
    end
    @source.write("false")
    assert_raises(OPSd::Manifest::ValidationError) { @operations.validate(manifest_path: @source) }
    refute output.exist?
    refute @root.join("opsd.lock.yaml").exist?
  end
end
