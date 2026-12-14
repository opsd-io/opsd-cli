# frozen_string_literal: true

require "minitest/autorun"
require "opsd/cli"
require "opsd/renderer"

class ManagedOutputTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def setup
    @dir = Pathname(Dir.mktmpdir)
    @out = @dir.join("render")
    @source = @dir.join("manifest.yaml")
    @data = YAML.load_file(File.join(ROOT, "examples/kubernetes-environment.yaml"))
    @source.write(YAML.dump(@data))
    @lock = { "revision" => "original" }
    @dir.join("opsd.lock.yaml").write(YAML.dump(@lock))
    render
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def render
    OPSd::Renderer.new(app_root: ROOT, workspace_root: ROOT).render(OPSd::Manifest.new(@data), @out, module_lock: @lock)
  end

  def test_portable_and_read_only
    moved = @dir.join("moved")
    @out.rename(moved)
    render
    assert_equal moved.join(".opsd-managed.json").read, @out.join(".opsd-managed.json").read
    output = OPSd::ManagedOutput.new(moved)
    assert_equal [[], false], output.compare(source: @source)
    moved.join("main.tf").write("private string")
    moved.join("outputs.tf").unlink
    moved.join("link").make_symlink(@dir)
    @source.write(YAML.dump(@data.merge("kind" => "other")))
    @dir.join("opsd.lock.yaml").unlink
    changes, changed = output.compare(source: @source)
    assert changed
    assert_equal [%w[modified main.tf], %w[missing outputs.tf], %w[unmanaged link], %w[input manifest], %w[input lock]], changes
    assert_equal "private string", moved.join("main.tf").read
    stdout, = capture_io { assert_equal 1, assert_raises(SystemExit) { OPSd::CLI.run(["diff", moved.to_s]) }.status }
    refute_includes stdout, "private string"
  end

  def test_invalid_missing_and_symlinked_baseline
    baseline = @out.join(".opsd-managed.json")
    baseline.write("{")
    assert_raises(RuntimeError) { OPSd::ManagedOutput.new(@out).compare }
    baseline.unlink
    capture_io { assert_equal 2, assert_raises(SystemExit) { OPSd::CLI.run(["diff", @out.to_s]) }.status }
    baseline.make_symlink(@source)
    assert_raises(RuntimeError) { OPSd::ManagedOutput.new(@out).compare }
  end

  def test_policy_controls_unmanaged_files_and_recording
    @out.join("extra").write("x")
    assert OPSd::ManagedOutput.new(@out).compare.last
    @data["spec"]["policies"].delete("drift_detection")
    @out = @dir.join("informational")
    render
    @out.join("extra").write("x")
    refute OPSd::ManagedOutput.new(@out).compare.last
    @data["spec"]["policies"]["managed_output"] = false
    @out = @dir.join("unmanaged")
    render
    refute @out.join(".opsd-managed.json").exist?
  end
end
