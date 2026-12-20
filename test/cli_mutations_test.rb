# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "tempfile"
require "open3"
require "opsd/cli"
require_relative "support/cli_workspace"

class CliMutationsTest < Minitest::Test
  include CliWorkspace

  def test_explicit_help_succeeds_without_touching_the_manifest
    with_manifest do |path|
      before = File.binread(path)
      [%w[help add], %w[add help], %w[add -h]].each do |argv|
        stdout, stderr, status = run_process(path, *argv)
        assert status.success?, stderr
        assert_empty stderr
        assert_includes stdout, "opsd add database postgres demo.yaml --id primary-db"
        assert_includes stdout, "cache <engine>"
        assert_includes stdout, "node <type>"
      end
      [%w[help add database], %w[add database --help]].each do |argv|
        stdout, stderr, status = run_process(path, *argv)
        assert status.success?, stderr
        assert_empty stderr
        assert_includes stdout, "Usage: opsd add database <engine> <manifest.yaml> [--id <id>]"
      end
      assert_equal before, File.binread(path)
    end
  end

  def test_incomplete_or_malformed_mutations_fail_before_writing
    with_manifest do |path|
      before = File.binread(path)
      [
        %w[add], %w[add database manifest.yaml], %w[add cache manifest.yaml], %w[add node manifest.yaml],
        %w[add database manifest.yaml --id primary-db], %w[add database postgres manifest.yaml --id],
        %w[add database postgres manifest.yaml --id --unknown], %w[add object-storage manifest.yaml --bogus],
        %w[add database postgres manifest.yaml --id x --id y], %w[add node vm manifest.yaml --id example],
        %w[resize database manifest.yaml], %w[scale compute-group manifest.yaml primary --replicas],
        %w[scale compute-group manifest.yaml primary --replicas 2 --replicas 3],
        %w[attach compute-group manifest.yaml primary --to], %w[detach compute-group manifest.yaml],
        %w[remove compute-group manifest.yaml], %w[remove compute-group manifest.yaml primary --bogus]
      ].each do |argv|
        stdout, stderr, status = run_process(path, *argv)
        assert_equal 1, status.exitstatus, argv.inspect
        assert_empty stdout
        assert_includes stderr, "Usage: opsd #{argv.first}"
        assert_includes stderr, "Expected engine followed by manifest path" if argv == %w[add database manifest.yaml]
        assert_equal before, File.binread(path)
      end
    end
  end

  def test_typed_and_untyped_add_commands_persist_the_expected_entries
    with_manifest do |path|
      [
        %w[add database postgres manifest.yaml --id primary-db],
        %w[add object-storage manifest.yaml --id assets-main]
      ].each do |argv|
        stdout, stderr, status = run_process(path, *argv)
        assert status.success?, stderr
        assert_empty stderr
        assert_includes stdout, "Updated manifest: manifest.yaml"
      end
      spec = YAML.load_file(path).fetch("spec")
      assert_equal %w[primary-db postgres], spec["databases"].first.values_at("id", "engine")
      assert_equal "assets-main", spec["object_storage"].first["id"]
    end
  end

  def test_add_and_remove_preserve_unrelated_resources_and_clean_up_references
    with_manifest do |path|
      run_command("add", "database", "postgres", path)
      run_command("add", "cache", "valkey", path)
      run_command("add", "object-storage", path)
      run_command("add", "cdn-endpoint", path, "--origin", "assets-main", "--domain", "example.org")
      run_command("add", "compute-group", path, "--id", "worker", "--role", "worker", "--type", "vm",
                  "--profile", "s-1vcpu-1gb", "--link", "db-main", "--link", "db-main", "--link", "cache-main")
      spec = YAML.load_file(path).fetch("spec")
      assert_equal %w[db-main cache-main], spec["compute_groups"].last["links"]
      assert_equal "assets", spec["cdn_endpoints"].first.dig("dns", "record")

      run_command("remove", "database", path, "db-main")
      run_command("remove", "object-storage", path, "assets-main")
      spec = YAML.load_file(path).fetch("spec")
      assert_empty spec["databases"]
      assert_empty spec["object_storage"]
      assert_empty spec["cdn_endpoints"]
      assert_equal ["cache-main"], spec["compute_groups"].last["links"]
      assert_equal "cache-main", spec["caches"].first["id"]
    end
  end

  def test_attach_is_idempotent_and_removal_cleans_up_attachments
    with_manifest do |path|
      run_command("add", "load-balancer", path, "--id", "web", "--visibility", "public",
                  "--port", "80", "--target-port", "8080")
      attach = ["attach", "compute-group", path, "primary", "--to", "web"]
      2.times { run_command(*attach) }
      assert_equal ["web"], YAML.load_file(path).dig("spec", "compute_groups", 0, "attach_to")
      run_command("detach", "compute-group", path, "primary", "--from", "web")
      refute YAML.load_file(path).dig("spec", "compute_groups", 0).key?("attach_to")
      run_command(*attach)
      run_command("remove", "load-balancer", path, "web")
      refute YAML.load_file(path).dig("spec", "compute_groups", 0).key?("attach_to")
    end
  end

  def test_scale_changes_only_the_requested_field
    with_manifest do |path|
      stdout = run_command("scale", "compute-group", path, "primary", "--replicas", "3")
      assert_includes stdout, "Scaled compute group: primary -> 3 replicas"
      expected = supported_manifest
      expected["spec"]["compute_groups"].first["replicas"] = 3
      assert_equal expected, YAML.load_file(path)
    end
  end

  def test_invalid_changes_never_rewrite_the_file
    with_manifest do |path|
      original = File.binread(path)
      [
        ["resize", "compute-group", path, "primary", "--profile", "unsupported"],
        ["add", "cache", "postgres", path],
        ["add", "cdn-endpoint", path, "--origin", "absent"],
        ["scale", "compute-group", path, "primary", "--replicas", "invalid"],
        ["remove", "database", path, "absent"],
        ["attach", "compute-group", path, "primary", "--to", "absent"]
      ].each do |argv|
        _, stderr = capture_io { assert_equal 1, assert_raises(SystemExit) { OPSd::CLI.run(argv) }.status }
        refute_empty stderr
        assert_equal original, File.binread(path)
      end
    end
  end

  def test_capability_violation_leaves_valid_input_untouched
    with_manifest do |path|
      blueprint = File.join(File.dirname(path), "modules/digitalocean/blueprints/droplet-single.yaml")
      data = YAML.load_file(blueprint)
      data["variants"].first["capabilities"] = { "editable" => { "caches" => { "add" => false } } }
      File.write(blueprint, YAML.dump(data))
      original = File.binread(path)

      _, stderr = capture_io do
        assert_raises(SystemExit) { OPSd::CLI.run(["add", "cache", "valkey", path]) }
      end
      assert_includes stderr, "capability violation"
      assert_equal original, File.binread(path)
    end
  end

  def test_short_write_leaves_the_original_manifest_intact_and_allows_retry
    create = Tempfile.method(:create)
    short_write = lambda do |*args, **options, &block|
      create.call(*args, **options) do |file|
        write = file.method(:write)
        file.stub(:write, ->(bytes) { write.call(bytes.byteslice(0, 12)) }) { block.call(file) }
      end
    end

    assert_failed_save_and_retry(Tempfile, :create, short_write, "Incomplete write")
  end

  def test_failed_rename_leaves_the_original_manifest_intact_and_allows_retry
    failure = ->(*) { raise Errno::EIO, "injected rename failure" }
    assert_failed_save_and_retry(File, :rename, failure, "injected rename failure")
  end

  def test_stale_edit_cannot_overwrite_a_newer_edit_or_recreate_a_deleted_file
    with_manifest do |path|
      stale = OPSd::ManifestUpdate.new(path)
      run_command("scale", "compute-group", path, "primary", "--replicas", "3")
      newer = File.binread(path)
      error = assert_raises(RuntimeError) { stale.publish(stale.source) }
      assert_includes error.message, "Manifest changed during edit"
      assert_equal newer, File.binread(path)

      pending = OPSd::ManifestUpdate.new(path)
      File.unlink(path)
      assert_raises(RuntimeError) { pending.publish(newer) }
      refute File.exist?(path)
      assert_empty Dir.glob(File.join(File.dirname(path), ".opsd-manifest-*"))
    end
  end

  def test_conflict_check_detects_changes_to_contents_and_permissions_in_place
    with_manifest do |path|
      update = OPSd::ManifestUpdate.new(path)
      other = "# another editor\n" + update.source
      File.binwrite(path, other)
      assert_raises(RuntimeError) { update.publish(update.source) }
      assert_equal other, File.binread(path)

      pending = OPSd::ManifestUpdate.new(path)
      File.chmod(0o444, path)
      assert_raises(RuntimeError) { pending.publish(update.source) }
      assert_equal 0o444, File.stat(path).mode & 0o777
      assert_equal other, File.binread(path)
    end
  end

  def test_read_only_manifest_cannot_be_replaced_via_a_writable_directory
    with_manifest do |path|
      File.chmod(0o444, path)
      original = File.binread(path)
      assert_includes failed_scale(path), "Permission denied"
      assert_equal original, File.binread(path)
      assert_equal 0o444, File.stat(path).mode & 0o777
    end
  end

  def test_edit_refuses_to_replace_links
    with_manifest do |path|
      original = File.binread(path)
      link = "#{path}.link"
      File.symlink(path, link)
      assert_includes failed_scale(link), "regular file"
      assert File.symlink?(link)
      File.unlink(link)
      File.link(path, link)
      assert_includes failed_scale(path), "hard link"
      assert File.identical?(path, link)
      assert_equal original, File.binread(path)
    end
  end

  private

  def failed_scale(path)
    stdout, stderr = capture_io do
      error = assert_raises(SystemExit) { OPSd::CLI.run(["scale", "compute-group", path, "primary", "--replicas", "2"]) }
      assert_equal 1, error.status
    end
    assert_empty stdout
    stderr
  end

  def assert_failed_save_and_retry(target, method, failure, message)
    with_manifest do |path|
      File.chmod(0o640, path)
      original = File.binread(path)
      entries = Dir.children(File.dirname(path)).sort
      target.stub(method, failure) { assert_includes failed_scale(path), message }
      assert_equal original, File.binread(path)
      assert_equal 0o640, File.stat(path).mode & 0o777
      assert_equal entries, Dir.children(File.dirname(path)).sort

      run_command("scale", "compute-group", path, "primary", "--replicas", "2")
      expected = YAML.safe_load(original)
      expected.dig("spec", "compute_groups", 0)["replicas"] = 2
      assert_equal expected, YAML.safe_load_file(path)
      assert_equal 0o640, File.stat(path).mode & 0o777
      assert_equal entries, Dir.children(File.dirname(path)).sort
    end
  end

  def run_process(path, *args)
    Open3.capture3({ "RUBY_BIN" => RbConfig.ruby }, File.expand_path("../bin/opsd", __dir__), *args, chdir: File.dirname(path))
  end

  def run_command(*args)
    stdout, stderr = capture_io { OPSd::CLI.run(args) }
    assert_empty stderr
    stdout
  end

  def with_manifest
    Dir.mktmpdir("opsd-mutations") do |workspace|
      write_workspace_fixtures(workspace)
      path = File.join(workspace, "manifest.yaml")
      File.write(path, YAML.dump(supported_manifest))
      with_opsd_env(workspace) { yield path }
    end
  end
end
