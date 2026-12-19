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

  def test_short_lock_write_keeps_previous_bytes_and_allows_clean_retry
    lock = lock_without_cli_metadata
    before = snapshot
    original_open = File.method(:open)
    short_write = lambda do |path, *args, **kwargs, &block|
      unless File.basename(path) == "opsd.lock.yaml" && args.first.to_s.start_with?("w")
        next original_open.call(path, *args, **kwargs, &block)
      end

      original_open.call(path, *args, **kwargs) do |file|
        write = file.method(:write)
        file.stub(:write, ->(bytes) { write.call(bytes.byteslice(0, 12)) }) { block.call(file) }
      end
    end

    File.stub(:open, short_write) do
      error = assert_raises(IOError) { render }
      assert_includes error.message, "Incomplete write"
    end
    assert_equal before, snapshot
    assert_clean_retry
    assert_equal 0o640, lock.stat.mode & 0o777
  end

  def test_failed_publication_restores_the_original_lock_or_removes_a_new_one
    lock = @root.join("opsd.lock.yaml")
    [false, true].each do |existing|
      lock_without_cli_metadata if existing
      before = snapshot
      fail_publish = lambda do |_, _|
        assert_equal OPSd::VERSION, YAML.safe_load_file(lock).dig("opsd_cli", "version")
        raise Errno::EIO, "injected publication failure"
      end
      OPSd::RenderOutput.stub(:rename_exclusive, fail_publish) do
        assert_raises(Errno::EIO) { render }
      end
      assert_equal before, snapshot
      assert_clean_retry
      @root.join("live").rename(@root.join("first")) unless existing
    end
  end

  def test_conflicting_output_is_preserved_and_never_owns_the_lock_update
    lock = lock_without_cli_metadata
    original = lock.binread
    target = @root.join("live")
    publish = OPSd::RenderOutput.method(:rename_exclusive)
    competitor = lambda do |source, destination|
      target.mkdir
      target.join("user.txt").write("keep")
      publish.call(source, destination)
    end
    OPSd::RenderOutput.stub(:rename_exclusive, competitor) do
      assert_match(/overwrite/, assert_raises(RuntimeError) { render }.message)
    end
    assert_equal original, lock.binread
    assert_equal "keep", target.join("user.txt").read
    before = snapshot
    assert_match(/overwrite/, assert_raises(RuntimeError) { render }.message)
    assert_equal before, snapshot
  end

  def test_a_lock_edited_during_staging_is_never_replaced
    lock = lock_without_cli_metadata
    previous = OPSd::ModuleLock.read(lock)
    update = OPSd::RenderLock.new(lock, previous:, updated: previous.merge("opsd_cli" => { "version" => OPSd::VERSION }))
    edited = YAML.dump(previous.merge("user" => "change"))
    error = assert_raises(RuntimeError) do
      OPSd::RenderOutput.publish(@root.join("live"), lock_update: update) { lock.write(edited) }
    end
    assert_includes error.message, "Workspace lock changed"
    assert_equal edited, lock.read
    refute @root.join("live").exist?
    assert_empty @root.glob(".opsd-{lock,render}-*")
  end

  def test_rollback_preserves_a_concurrent_lock_edit_and_reports_the_backup
    lock = lock_without_cli_metadata
    original = lock.binread
    conflict = lambda do |_, _|
      lock.write("concurrent change")
      raise Errno::EIO, "injected publication failure"
    end
    OPSd::RenderOutput.stub(:rename_exclusive, conflict) do
      error = assert_raises(RuntimeError) { render }
      assert_includes error.message, "Workspace lock changed"
      backup = @root.glob(".opsd-lock-*/previous").fetch(0)
      assert_includes error.message, backup.to_s
      assert_equal original, backup.binread
    end
    assert_equal "concurrent change", lock.read
    refute @root.join("live").exist?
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

  private

  def render
    @operations.render(manifest_path: @source, output_dir: @root.join("live"))
  end

  def lock_without_cli_metadata
    path = @operations.render(manifest_path: @source, output_dir: @root.join("seed")).lock_path
    data = YAML.safe_load_file(path).except("opsd_cli")
    path.write("# original lock formatting\n" + YAML.dump(data))
    path.chmod(0o640)
    path
  end

  def snapshot
    @root.glob("**/*", File::FNM_DOTMATCH).to_h do |path|
      [path.to_s, path.directory? ? :directory : [path.binread, path.stat.mode]]
    end
  end

  def assert_clean_retry
    render
    assert_equal [[], false], OPSd::ManagedOutput.new(@root.join("live")).compare(source: @source)
  end
end
