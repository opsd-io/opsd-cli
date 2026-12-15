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

  def test_post_init_extras_are_concise_and_preserve_exit_policy
    [true, false].each do |strict|
      unless strict
        @data["spec"]["policies"].delete("drift_detection")
        @source.write(YAML.dump(@data))
        @out = @dir.join("informational")
        render
      end
      assert_equal ["No changes\n", 0], cli_diff
      modules = @out.join(".terraform/modules")
      modules.mkpath
      10.times { |i| modules.join("module-#{i}.tf").write("module contents") }
      @out.join(".terraform.lock.hcl").write("provider pin")
      extras = <<~REPORT
        provider-lock ".terraform.lock.hcl"
        working ".terraform/"
      REPORT
      assert_equal [extras, strict ? 1 : 0], cli_diff

      @out.join("main.tf").write("private hand edit")
      @out.join("outputs.tf").unlink
      @out.join("notes.txt").write("note")
      @dir.join("opsd.lock.yaml").write(YAML.dump(@lock.merge("helm_charts" => { "example" => "revision" })))
      report = <<~REPORT
        modified "main.tf"
        missing "outputs.tf"
        provider-lock ".terraform.lock.hcl"
        unmanaged "notes.txt"
        working ".terraform/"
        input "lock"
      REPORT
      assert_equal [report, 1], cli_diff("--manifest", @source.to_s)
      assert_equal "provider pin", @out.join(".terraform.lock.hcl").read
      assert_equal "module contents", modules.join("module-0.tf").read
      @dir.join("opsd.lock.yaml").write(YAML.dump(@lock))
    end
  end

  def test_working_paths_do_not_hide_symlinks_or_similarly_named_user_files
    @out.join(".terraform").make_symlink(@dir)
    @out.join(".terraform.lock.hcl").make_symlink(@source)
    @out.join(".terraform.tfvars").write("custom")
    @out.join("nested/.terraform").mkpath
    @out.join("nested/.terraform/custom").write("custom")
    assert_equal [<<~REPORT, 1], cli_diff
      unmanaged ".terraform"
      unmanaged ".terraform.lock.hcl"
      unmanaged ".terraform.tfvars"
      unmanaged "nested/.terraform/custom"
    REPORT
  end

  def test_repeat_render_keeps_existing_state_and_edits_through_failure_and_retry
    original = @out
    original.join("main.tf").open("a") { |file| file.puts "# local edit" }
    original.join("terraform.tfstate").write('{"serial":8}')
    original.join("notes.txt").write("keep")
    previous = original.children.select(&:file?).to_h { |file| [file, file.read] }
    config = @data.dig("spec", "compute_groups", 0, "config")
    config["node_count"] = 2
    @data.dig("spec", "compute_groups", 0)["replicas"] = 2
    @source.write(YAML.dump(@data))
    assert_match(/Refusing to overwrite/, assert_raises(RuntimeError) { render }.message)

    @out = @dir.join("proposed")
    OPSd::KubernetesLayerRenderer.stub(:new, ->(**) { raise "late failure" }) do
      assert_equal "late failure", assert_raises(RuntimeError) { render }.message
    end
    refute @out.exist?
    assert_empty @dir.glob(".opsd-render-*")
    render
    assert_equal ["No changes\n", 0], cli_diff("--manifest", @source.to_s)
    assert_match(/^node_count\s+= 1$/, original.join("opsd.auto.tfvars").read)
    assert_match(/^node_count\s+= 2$/, @out.join("opsd.auto.tfvars").read)
    refute @out.join("terraform.tfstate").exist?
    refute @out.join("notes.txt").exist?
    refute_includes @out.join("main.tf").read, "# local edit"
    previous.each { |file, content| assert_equal content, file.read }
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

  private

  def cli_diff(*args)
    status = 0
    stdout, = capture_io do
      OPSd::CLI.run(["diff", @out.to_s, *args])
    rescue SystemExit => e
      status = e.status
    end
    [stdout, status]
  end
end
