# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "json"
require "rubygems/package"
require "zlib"
require "pathname"
require "tmpdir"
require "yaml"
require "opsd/module_lock"

class SynchronizedInitTest < Minitest::Test
  APP = Pathname(__dir__).parent.expand_path
  REPO = "https://github.com/opsd-io/modules-digitalocean.git"
  TAG = "v0.3.0"
  RELEASE = "43831065adb68e6a4464da1d7686e5fb89c974ae"

  def test_development_setup_from_empty_workspace
    # Match the reviewed commands before running them. Never execute arbitrary Markdown.
    preview = <<~'BASH'
      (
        set -eu
        ruby -e 'abort "Check .ruby-version" unless RUBY_ENGINE == "ruby" && RUBY_VERSION == File.read(".ruby-version").strip'
        opsd="$PWD/bin/opsd"
        RUBY_BIN="$(ruby -rrbconfig -e 'print RbConfig.ruby')"
        export RUBY_BIN
        unset OPSD_APP_ROOT OPSD_PROFILE OPSD_MODULES_OFFLINE OPSD_MODULES_DIGITALOCEAN_REPO
        unset DIGITALOCEAN_TOKEN TF_VAR_digitalocean_token
        export OPSD_MODULES_DIGITALOCEAN_REF=v0.3.0
        OPSD_WORKSPACE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/opsd-dev.XXXXXXXX")"
        export OPSD_WORKSPACE_ROOT
        cd "$OPSD_WORKSPACE_ROOT"
        printf 'Workspace: %s\n' "$PWD"

        "$opsd" version
        printf 'digitalocean\nfra1\n' | "$opsd" config profile create dev
        "$opsd" config profile use dev
        "$opsd" config profile current
        "$opsd" list blueprints
        "$opsd" init blueprint kubernetes-foundation demo.yaml --variant kubernetes
        "$opsd" validate manifest demo.yaml
        "$opsd" render manifest demo.yaml --output live
        "$opsd" diff live --manifest demo.yaml
      )
    BASH
    guide = APP.join("docs/getting-started/development-setup.md").read
    assert_includes guide, "```bash\n#{preview}```"

    Dir.mktmpdir("opsd development ") do |dir|
      root = Pathname(dir).realpath
      home = root.join("home")
      home.mkpath
      @env = { "HOME" => home.to_s, "TMPDIR" => root.to_s, "GIT_ALLOW_PROTOCOL" => "file",
               "GIT_CONFIG_NOSYSTEM" => "1", "GIT_CONFIG_GLOBAL" => File::NULL,
               "PATH" => "#{File.dirname(RbConfig.ruby)}:#{ENV.fetch('PATH')}" }
      provider = provider_checkout(root)
      @commit = git(provider, "rev-parse", "#{TAG}^{commit}")
      @env.merge!("GIT_CONFIG_COUNT" => "1", "GIT_CONFIG_KEY_0" => "url.#{provider}.insteadOf",
                  "GIT_CONFIG_VALUE_0" => REPO, "OPSD_PROFILE" => "unrelated", "OPSD_WORKSPACE_ROOT" => home.to_s)

      output, result = Open3.capture2e(@env, "bash", "-c", preview, chdir: APP, unsetenv_others: true)
      assert result.success?, output
      assert_includes output, "Current profile: dev"
      assert_includes output, "kubernetes-foundation"
      assert_includes output, "Manifest is valid: demo.yaml"
      assert_includes output, "Rendered stack: live"
      assert_equal "No changes", output.lines.last.strip
      refute home.join(".opsd").exist?
      workspaces = root.glob("opsd-dev.*")
      assert_equal 1, workspaces.size
      workspace = workspaces.first
      profile = YAML.safe_load_file(workspace.join(".opsd/config")).dig("profiles", "dev")
      assert_equal({ "provider" => "digitalocean", "region" => "fra1" }, profile)
      %w[demo.yaml live/main.tf live/opsd.auto.tfvars].each { |file| assert workspace.join(file).file?, file }
      assert_pin(workspace.join("live/opsd.lock.yaml"), "provider_modules")
    end
  end

  def test_sync_then_init_never_uses_an_enclosing_git_repository
    with_synced_workspace do |tree|
      round_trip("outside")
      round_trip("nested/outside")
      original = @lock.binread
      assert_includes cli("modules", "sync", "nested/outside.yaml"), @lock.to_s
      assert_equal original, @lock.binread
      refute @workspace.join("nested/opsd.lock.yaml").exist?
      @lock.delete
      assert_includes cli("diff", "nested/outside-live", "--manifest", "nested/outside.yaml", status: 1), 'input "lock"'

      assert_missing_lock("missing.yaml")
      @lock.binwrite(original)

      @workspace.join("client.txt").write("Unrelated parent repository")
      commit(@workspace, "client.txt")
      refute_equal @commit, git(@workspace, "rev-parse", "HEAD")
      round_trip("inside")
      round_trip("nested/inside")
      @lock.delete
      assert_missing_lock("nested/missing.yaml")
      @lock.binwrite(original)

      tree.join("changed.tf").write("# edited locally")
      assert_includes init("stale.yaml", status: 1), "Synchronized modules changed"
      assert_includes cli("validate", "manifest", "nested/inside.yaml", status: 1), "Synchronized modules changed"
      assert_includes cli("render", "manifest", "nested/inside.yaml", "--output", "stale", status: 1), "Synchronized modules changed"
      refute @workspace.join("stale").exist?
      refute @workspace.join("stale.yaml").exist?
      assert_equal original, @lock.binread
    end
  end

  def test_diff_rejects_ambiguous_adjacent_and_inherited_locks
    with_synced_workspace do
      init("nested/env.yaml")
      cli("render", "manifest", "nested/env.yaml", "--output", "live")
      original = @lock.read
      diff = %w[diff live --manifest nested/env.yaml]
      ambiguous = {
        "second document" => original + "---\nextra: true\n",
        "duplicate key" => original.sub("provider_modules:\n", "provider_modules:\n  commit: #{@commit}\n")
      }

      [@lock, @workspace.join("nested/opsd.lock.yaml")].each do |lock|
        ambiguous.each do |diagnostic, contents|
          lock.write(contents)
          assert_includes cli(*diff, status: 2), diagnostic
          assert_includes cli("diff", "live"), "No changes"
          assert_equal contents, lock.read
        end
        lock.write(original)
        assert_includes cli(*diff), "No changes"
        lock.write(original + "extra: true\n")
        assert_includes cli(*diff, status: 1), 'input "lock"'
        lock.write(original)
      end
    end
  end

  def test_standard_and_platform_publication_verify_every_pin
    with_synced_workspace do
      original = @lock.binread
      { "standard" => [], "platform" => ["--include-platform"] }.each do |name, options|
        render = ["render", "manifest", "seed.yaml", "--output", name, *options]
        each_invalid_lock(@lock) do |invalid|
          assert_match(/module|lock/i, cli(*render, status: 1))
          assert_equal invalid, @lock.binread
          refute @workspace.join(name).exist?
        end

        cli(*render)
        rendered = @workspace.join(name)
        main = rendered.join("main.tf").binread
        export = ["export", "exit-pack", name, "--output", "#{name}.tar.gz"]
        archive = @workspace.join("#{name}.tar.gz")
        each_invalid_lock(rendered.join("opsd.lock.yaml")) do |invalid|
          assert_match(/module|lock/i, cli(*export, status: 1))
          assert_equal invalid, rendered.join("opsd.lock.yaml").binread
          assert_equal main, rendered.join("main.tf").binread
          refute archive.exist?
        end
        cli(*export)
        assert_archive_pins(archive)
        assert_equal main, rendered.join("main.tf").binread
        assert_equal YAML.safe_load(original).fetch("provider_modules"), YAML.safe_load_file(@lock).fetch("provider_modules")
      end
    end
  end

  def test_read_only_workspace_lock_is_preserved_and_retry_has_clean_diff
    with_synced_workspace do
      init("nested/env.yaml")
      original = @lock.binread
      refute YAML.safe_load(original).key?("opsd_cli")
      @lock.chmod(0o444)
      args = %w[render manifest nested/env.yaml --output nested/live]
      assert_includes cli(*args, status: 1), "opsd.lock.yaml"
      assert_equal original, @lock.binread
      refute @workspace.join("nested/live").exist?
      assert_empty @workspace.glob("**/.opsd-{lock,render}-*")

      @lock.chmod(0o640)
      cli(*args)
      assert_includes cli("diff", "nested/live", "--manifest", "nested/env.yaml"), "No changes"
      assert_equal 0o640, @lock.stat.mode & 0o777

      # A repeat render with unchanged pins must not require write access.
      @lock.chmod(0o444)
      previous = @lock.stat.ino
      cli("render", "manifest", "nested/env.yaml", "--output", "nested/repeat")
      assert_equal previous, @lock.stat.ino
      assert_includes cli("diff", "nested/repeat", "--manifest", "nested/env.yaml"), "No changes"
    end
  end

  def test_lock_selection_respects_local_locks_and_workspace_boundaries
    Dir.mktmpdir do |dir|
      root = Pathname(dir).join("client")
      root.join("nested").mkpath
      shared = root.join("opsd.lock.yaml")
      local = root.join("nested/opsd.lock.yaml")
      resolve = ->(path) { OPSd::ModuleLock.path_for(root.join(path), workspace_root: root) }
      shared.write(YAML.dump("provider_modules" => { "version" => TAG }))
      assert_equal local, resolve.call("nested/source.yaml")
      shared.write(YAML.dump("kubernetes_modules" => {}))
      assert_equal shared, resolve.call("nested/source.yaml")
      shared.write(YAML.dump("provider_modules" => { "tree_sha256" => "digest" }))
      assert_equal shared, resolve.call("nested/source.yaml")
      assert_equal shared, resolve.call("new/sub/source.yaml")
      local.write("invalid")
      assert_equal local, resolve.call("nested/source.yaml")
      assert_equal root.parent.join("opsd.lock.yaml"), resolve.call("../outside.yaml")
      root.join("outside").make_symlink(root.parent)
      assert_equal root.join("outside/opsd.lock.yaml"), resolve.call("outside/source.yaml")
    end
  end

  private

  def with_synced_workspace
    Dir.mktmpdir("opsd modules ") do |dir|
      root = Pathname(dir).realpath
      @workspace = root.join("client workspace")
      @workspace.join(".opsd").mkpath
      @workspace.join(".opsd/config").write(YAML.dump("profiles" => { "local" => { "provider" => "digitalocean" } }))
      @env = { "OPSD_PROFILE" => "local", "OPSD_APP_ROOT" => APP.to_s, "OPSD_WORKSPACE_ROOT" => @workspace.to_s,
               "RUBY_BIN" => RbConfig.ruby, "GIT_ALLOW_PROTOCOL" => "file", "GIT_CONFIG_NOSYSTEM" => "1",
               "GIT_CONFIG_GLOBAL" => File::NULL, "GIT_CEILING_DIRECTORIES" => root.to_s }
      provider = provider_checkout(root)
      @commit = git(provider, "rev-parse", "#{TAG}^{commit}")
      kube = root.join("kube")
      kube.mkpath
      kube.join("README").write("No charts required for this blueprint.\n")
      commit(kube)
      @env.merge!("GIT_CONFIG_COUNT" => "1", "GIT_CONFIG_KEY_0" => "url.#{provider}.insteadOf",
                  "GIT_CONFIG_VALUE_0" => REPO, "OPSD_MODULES_DIGITALOCEAN_REPO" => REPO,
                  "OPSD_MODULES_DIGITALOCEAN_REF" => TAG, "OPSD_MODULES_OFFLINE" => nil,
                  "OPSD_MODULES_KUBERNETES_REPO" => kube.to_s, "OPSD_MODULES_KUBERNETES_REF" => git(kube, "rev-parse", "HEAD"))
      init("seed.yaml")
      cli("modules", "sync", "seed.yaml")
      @env["OPSD_MODULES_OFFLINE"] = "1"
      @lock = @workspace.join("opsd.lock.yaml")
      tree = @workspace.join("modules/digitalocean")
      refute tree.join(".git").exist?
      assert_pin(@lock, "provider_modules")

      yield tree
    end
  end

  def each_invalid_lock(file)
    original = file.binread
    changes = { "provider" => "other", "repo" => "https://example.invalid/other.git", "version" => "v9",
                "commit" => "b" * 40, :short => @commit[0, 8], :missing => nil }
    changes.each do |field, value|
      lock = YAML.safe_load(original)
      if field == :missing
        lock.delete("provider_modules")
      else
        lock.fetch("provider_modules")[field == :short ? "commit" : field] = value
      end
      file.write(YAML.dump(lock))
      yield file.binread
    end
    file.binwrite(original)
  end

  def assert_archive_pins(archive)
    files = {}
    Zlib::GzipReader.open(archive) do |stream|
      Gem::Package::TarReader.new(stream).each { |entry| files[entry.full_name] = entry.read if entry.file? }
    end
    release = JSON.parse(files.fetch("exit-pack/opsd.exit-pack.json")).fetch("module_release")
    pin = YAML.safe_load(files.fetch("exit-pack/opsd.lock.yaml")).fetch("provider_modules")
    origin = YAML.safe_load(files.fetch("exit-pack/opsd.manifest.yaml")).dig("spec", "origin", "modules")
    assert_equal [REPO, TAG, @commit], release.values_at("repo", "version", "commit")
    assert_equal "digitalocean", release["provider"]
    assert_equal release, pin.slice("provider", "repo", "version", "commit")
    assert_equal release.except("provider"), origin
    assert_sources(files.fetch("exit-pack/main.tf"))
  end

  def provider_checkout(root)
    if ENV["OPSD_TEST_MODULE_GIT"]
      checkout = Pathname(ENV.fetch("OPSD_TEST_MODULE_GIT")).realpath
      assert_equal RELEASE, git(checkout, "rev-parse", "#{TAG}^{commit}")
      return checkout
    end

    provider = root.join("provider")
    FileUtils.cp_r(APP.join("test/fixtures/modules-digitalocean-v0.3.0"), provider)
    commit(provider)
    git(provider, "tag", TAG)
    provider
  end

  def commit(repo, target = ".")
    git(repo, "init", "-q")
    git(repo, "add", target)
    git(repo, "-c", "user.name=Test", "-c", "user.email=test@example.test", "commit", "-qm", "Fixture")
  end

  def git(repo, *args)
    out, err, status = Open3.capture3(@env, "git", "-C", repo.to_s, *args)
    assert status.success?, err
    out.strip
  end

  def cli(*args, status: 0)
    log, result = Open3.capture2e(@env, APP.join("bin/opsd").to_s, *args, chdir: @workspace)
    assert_equal status, result.exitstatus, "#{args.inspect}: #{log}"
    log
  end

  def init(path, status: 0)
    cli("init", "blueprint", "kubernetes-foundation", path, "--variant", "kubernetes", status:)
  end

  def assert_missing_lock(path)
    assert_includes init(path, status: 1), "opsd.lock.yaml"
    refute @workspace.join(path).exist?
    refute @lock.exist?
  end

  def assert_pin(file, *keys)
    pin = YAML.safe_load_file(file).dig(*keys)
    assert_equal [REPO, TAG, @commit], pin.values_at("repo", "version", "commit"), file.to_s
  end

  def assert_sources(main)
    sources = main.scan(/^module "[^"]+" \{(.*?)^\}/m)
    refute_empty sources
    sources.each do |(body)|
      assert_match(%r{^\s*source\s*=\s*"git::#{Regexp.escape(REPO)}//modules/[^"?]+\?ref=#{@commit}"}, body)
    end
  end

  def round_trip(name)
    source = "#{name}.yaml"
    output = @workspace.join("#{name}-live")
    before = @lock.binread
    init(source)
    assert_equal before, @lock.binread
    assert_pin(@workspace.join(source), "spec", "origin", "modules")
    cli("validate", "manifest", source)
    cli("render", "manifest", source, "--output", output.to_s)
    assert_pin(@lock, "provider_modules")
    assert_pin(output.join("opsd.lock.yaml"), "provider_modules")
    assert_pin(output.join("opsd.manifest.yaml"), "spec", "origin", "modules")
    assert_sources(output.join("main.tf").read)
    refute @workspace.join("nested/opsd.lock.yaml").exist?
    assert_includes cli("diff", output.to_s, "--manifest", source), "No changes"
  end
end
