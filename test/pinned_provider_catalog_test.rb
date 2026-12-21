# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "open3"
require "pathname"
require "yaml"

class PinnedProviderCatalogTest < Minitest::Test
  APP = Pathname(__dir__).parent.expand_path
  FIXTURE = APP.join("test/fixtures/modules-digitalocean-v0.3.0")
  VERSION = "v0.3.0"

  def setup
    @root = Pathname(Dir.mktmpdir).realpath
    @cache = @root.join(".opsd/cache/releases/digitalocean")
    @provider = @cache.join(VERSION, "modules/digitalocean")
    @provider.parent.mkpath
    FileUtils.cp_r(FIXTURE, @provider)
    git("init", "--quiet")
    git("add", ".")
    git("-c", "user.name=OPSd Test", "-c", "user.email=test@example.com", "commit", "-qm", "provider fixture")
    @manifest = @root.join("demo.yaml")
    data = YAML.safe_load_file(APP.join("examples/kubernetes-environment.yaml"))
    pin = data.dig("spec", "origin", "modules")
    git("remote", "add", "origin", pin.fetch("repo"))
    git("tag", VERSION)
    git("checkout", "--detach", VERSION)
    pin["commit"] = git("rev-parse", "HEAD")
    @manifest.write(YAML.dump(data))
    @lock = @root.join("opsd.lock.yaml")
    @lock.write(YAML.dump("provider_modules" => pin.merge("provider" => "digitalocean")))
    @root.join(".opsd/config").write(YAML.dump("profiles" => { "test" => { "provider" => "digitalocean" } }))
    @env = { "OPSD_PROFILE" => "test", "OPSD_WORKSPACE_ROOT" => @root.to_s, "RUBY_BIN" => RbConfig.ruby,
             "OPSD_MODULES_OFFLINE" => "1", "OPSD_MODULES_DIGITALOCEAN_REF" => nil }
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_changed_cached_catalog_is_rejected_without_discarding_work
    cli("render manifest demo.yaml --output live")
    metadata = @provider.join("opsd.yaml")
    metadata.write(metadata.read.gsub("s-2vcpu-4gb", "custom-size"))
    @env["OPSD_MODULES_DIGITALOCEAN_REF"] = VERSION
    before = snapshot
    ["init blueprint kubernetes-foundation new.yaml --variant kubernetes", "validate manifest demo.yaml",
     "verify config demo.yaml", "add database postgres demo.yaml --id db",
     "render manifest demo.yaml --output live"].each do |command|
      error = cli(command, success: false)
      assert_includes error, "Cached provider modules"
      assert_includes error, "move"
      assert_equal before, snapshot
    end
  end

  def test_online_and_offline_use_the_same_files_and_reject_staged_changes
    @env["OPSD_MODULES_OFFLINE"] = "0"
    cli("render manifest demo.yaml --output online")
    @env["OPSD_MODULES_OFFLINE"] = "1"
    cli("render manifest demo.yaml --output offline")
    assert_equal @root.join("online/opsd.auto.tfvars").read, @root.join("offline/opsd.auto.tfvars").read
    @provider.join("blueprints/extra.yaml").write("id: extra\n")
    assert_includes cli("validate manifest demo.yaml", success: false), "Cached provider modules"
    git("add", ".")
    @env["OPSD_MODULES_OFFLINE"] = "0"
    assert_includes cli("validate manifest demo.yaml", success: false), "Cached provider modules"
  end

  def test_unrelated_main_cannot_change_acceptance_or_rejection_of_a_locked_profile
    invalid = @root.join("invalid.yaml")
    invalid.write(@manifest.read.sub("profile: s-2vcpu-4gb", "profile: main-only"))
    2.times do |i|
      add_main if i == 1
      cli("validate manifest demo.yaml")
      before = snapshot
      assert_includes cli("validate manifest invalid.yaml", success: false), "Use one of: s-2vcpu-4gb"
      assert_equal before, snapshot
    end
  end

  def test_capabilities_and_rendered_sources_come_from_the_lock
    add_main(profile: "s-2vcpu-4gb")
    pin = YAML.safe_load_file(@lock)["provider_modules"]
    cli("verify config demo.yaml")
    %w[live repeated].each do |output|
      cli("render manifest demo.yaml --output #{output}")
      refs = @root.join(output, "main.tf").read.scan(/\?ref=([^"]+)"/).flatten
      assert_equal [pin.fetch("commit")], refs.uniq
      assert_equal pin, YAML.safe_load_file(@root.join(output, "opsd.lock.yaml"))["provider_modules"].except("resolved_at")
    end
    assert_equal VERSION, YAML.safe_load_file(@lock).dig("provider_modules", "version")
  end

  def test_edit_uses_locked_addons_and_capabilities
    add_main(profile: "s-2vcpu-4gb")
    cli("add database postgres demo.yaml --id db")
    assert_equal "db", YAML.safe_load_file(@manifest).dig("spec", "databases", 0, "id")
  end

  def test_locked_edit_still_requires_a_selected_profile
    @env["OPSD_PROFILE"] = nil
    @root.join(".opsd/config").delete
    before = snapshot
    assert_includes cli("scale compute-group demo.yaml primary --replicas 2", success: false), "No profile selected"
    assert_equal before, snapshot
  end

  def test_explicit_ref_without_lock_never_falls_back_to_main
    @lock.delete
    @env["OPSD_MODULES_DIGITALOCEAN_REF"] = VERSION
    add_main
    cli("validate manifest demo.yaml")
    @cache.join(VERSION).rename(@cache.join("other"))
    assert_includes cli("validate manifest demo.yaml", success: false), VERSION
  end

  def test_missing_metadata_in_selected_local_tree_is_not_filled_from_main
    @lock.delete
    @root.join("modules/digitalocean/blueprints").mkpath
    add_main
    error = cli("validate manifest demo.yaml", success: false)
    assert_includes error, "Provider metadata not found"
    assert_includes error, @root.join("modules/digitalocean/opsd.yaml").to_s
  end

  def test_missing_pin_cannot_use_main_or_change_the_workspace
    add_main(profile: "s-2vcpu-4gb")
    @cache.join(VERSION).rename(@cache.join("other"))
    before = snapshot
    %w[validate render].each do |command|
      args = "#{command} manifest demo.yaml"
      args += " --output live" if command == "render"
      error = cli(args, success: false)
      assert_includes error, VERSION
      assert_includes error, "opsd modules sync"
      assert_equal before, snapshot
    end
  end

  private

  def git(*args)
    out, status = Open3.capture2e("git", "-C", @provider.to_s, *args)
    assert status.success?, out
    out.strip
  end

  def add_main(profile: "main-only")
    main = @cache.join("main/modules/digitalocean")
    main.join("blueprints").mkpath
    main.join("opsd.yaml").write(YAML.dump("profiles" => { "compute" => { "kubernetes" => [profile] } }))
    blueprint = "blueprints/kubernetes-foundation.yaml"
    rules = FIXTURE.join(blueprint).read.sub("max_count: 1", "max_count: 0")
    main.join(blueprint).write(rules)
  end

  def cli(command, success: true)
    out, status = Open3.capture2e(@env, APP.join("bin/opsd").to_s, *command.split, chdir: @root.to_s)
    assert_equal success, status.success?, "#{command}: #{out}"
    out
  end

  def snapshot
    @root.glob("**/*", File::FNM_DOTMATCH).to_h { |p| [p, p.directory? ? :directory : p.binread] }
  end
end
