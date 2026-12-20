# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "yaml"
require "minitest/autorun"
require "opsd/config_store"

class ConfigStoreTest < Minitest::Test
  def test_private_modes_on_create_and_on_repair_of_existing_profiles
    Dir.mktmpdir do |workspace|
      store = OPSd::ConfigStore.new(workspace_root: workspace)
      previous = File.umask(0o022)
      begin
        store.set_profile_value("work", "region", "nyc1")
      ensure
        File.umask(previous)
      end
      assert_equal 0o700, store.path.dirname.stat.mode & 0o777
      assert_equal 0o600, store.path.stat.mode & 0o777
      store.path.dirname.chmod(0o755)
      store.path.chmod(0o644)
      assert_equal "nyc1", store.profile_value("work", "region")
      assert_equal 0o700, store.path.dirname.stat.mode & 0o777
      assert_equal 0o600, store.path.stat.mode & 0o777
      store.set_current_profile("work")
      assert_equal 0o600, store.path.stat.mode & 0o777
    end
  end

  def test_does_not_follow_links_when_securing_profiles
    Dir.mktmpdir do |workspace|
      store = OPSd::ConfigStore.new(workspace_root: workspace)
      target = Pathname(workspace).join("other")
      target.mkdir
      file = target.join("config")
      file.write("profiles: {}\n")
      file.chmod(0o644)
      File.symlink(target, store.path.dirname)
      assert_raises(RuntimeError) { store.ensure_profile("work") }
      store.path.dirname.unlink
      store.path.dirname.mkdir
      File.symlink(file, store.path)
      assert_raises(RuntimeError) { store.ensure_profile("work") }
      assert_equal 0o644, file.stat.mode & 0o777
      assert_equal "profiles: {}\n", file.read
    end
  end

  def test_stores_config_inside_workspace_opsd_directory
    Dir.mktmpdir("opsd-config") do |workspace|
      store = OPSd::ConfigStore.new(workspace_root: workspace)

      store.set_profile_value("work", "provider", "aws")
      assert_raises(RuntimeError) { store.set_profile_value("work", "token", "secret") }
      store.set_current_profile("work")

      assert_equal File.join(workspace, ".opsd", "config"), store.path.to_s
      data = YAML.load_file(store.path)
      assert_equal({ "provider" => "aws" }, data["profiles"]["work"])
      assert_equal "work", data["current_profile"]
      assert_equal %w[work], store.profile_names
      assert_equal "aws", store.profile_value("work", "provider")
      assert_equal "work", store.current_profile_name
    end
  end

  def test_delete_profile_updates_workspace_local_config
    Dir.mktmpdir("opsd-config") do |workspace|
      store = OPSd::ConfigStore.new(workspace_root: workspace)
      store.set_profile_value("work", "provider", "aws")
      store.set_current_profile("work")

      store.delete_profile("work")

      data = YAML.load_file(store.path)
      assert_equal({}, data.fetch("profiles", {}))
      assert_nil data["current_profile"]
      assert_nil store.current_profile_name
    end
  end

  def test_profile_unset_removes_empty_profiles
    Dir.mktmpdir("opsd-config") do |workspace|
      store = OPSd::ConfigStore.new(workspace_root: workspace)
      store.set_profile_value("work", "provider", "aws")

      store.unset_profile_value("work", "provider")

      data = YAML.load_file(store.path)
      assert_equal({}, data.fetch("profiles", {}))
    end
  end

  def test_unset_current_profile_clears_selection
    Dir.mktmpdir("opsd-config") do |workspace|
      store = OPSd::ConfigStore.new(workspace_root: workspace)
      store.set_profile_value("work", "provider", "aws")
      store.set_current_profile("work")

      store.unset_current_profile

      data = YAML.load_file(store.path)
      assert_nil data["current_profile"]
      assert_nil store.current_profile_name
    end
  end
end
