# frozen_string_literal: true

require "fileutils"
require "shellwords"
require "tmpdir"
require "yaml"
require "minitest/autorun"
require "opsd/module_catalog"

class ModuleCatalogTest < Minitest::Test
  def test_repository_and_exact_ref_have_distinct_online_and_offline_entries
    Dir.mktmpdir do |root|
      repos = %w[one two].map { |name| File.join(root, name) }
      env = {}
      catalog = OPSd::ModuleCatalog.new(workspace_root: root, env:)
      pins = {}
      repos.each do |repo|
        create_untagged_remote_repo(repo)
        env["OPSD_MODULES_DIGITALOCEAN_REPO"] = repo
        %w[release/qa release-qa].each do |ref|
          run!("git", "-C", repo, "commit", "--allow-empty", "-m", "#{repo} #{ref}")
          run!("git", "-C", repo, "tag", ref)
          env["OPSD_MODULES_DIGITALOCEAN_REF"] = ref
          pins[[repo, ref]] = git_output("git", "-C", repo, "rev-parse", "HEAD").strip
          assert_equal pins[[repo, ref]], catalog.resolve("digitalocean").fetch(:commit)
        end
      end
      env["OPSD_MODULES_OFFLINE"] = "1"
      pins.each do |(repo, ref), commit|
        env["OPSD_MODULES_DIGITALOCEAN_REPO"] = repo
        env["OPSD_MODULES_DIGITALOCEAN_REF"] = ref
        result = catalog.resolve("digitalocean")
        assert_equal [repo, ref, commit], result.values_at(:repo, :version, :commit)
      end
      env["OPSD_MODULES_DIGITALOCEAN_REF"] = "release+qa"
      assert_includes assert_raises(RuntimeError) { catalog.resolve("digitalocean") }.message, "release+qa"
      env.delete("OPSD_MODULES_DIGITALOCEAN_REF")
      assert_equal pins[[repos.last, "release/qa"]], catalog.resolve("digitalocean").fetch(:commit)
    end
  end

  def test_legacy_checkout_needs_a_matching_origin_and_ref
    Dir.mktmpdir do |root|
      repo = File.join(root, "origin")
      create_untagged_remote_repo(repo)
      run!("git", "-C", repo, "branch", "release/qa")
      folder = File.join(root, ".opsd/cache/releases/digitalocean/release-qa/modules/digitalocean")
      run!("git", "clone", "--branch", "release/qa", repo, folder)
      env = { "OPSD_MODULES_DIGITALOCEAN_REPO" => repo, "OPSD_MODULES_OFFLINE" => "1",
              "OPSD_MODULES_DIGITALOCEAN_REF" => "release-qa" }
      catalog = OPSd::ModuleCatalog.new(workspace_root: root, env:)
      assert_raises(RuntimeError) { catalog.resolve("digitalocean") }
      env["OPSD_MODULES_DIGITALOCEAN_REF"] = "release/qa"
      assert_equal "release/qa", catalog.resolve("digitalocean").fetch(:version)
      run!("git", "-C", folder, "remote", "remove", "origin")
      assert_raises(RuntimeError) { catalog.resolve("digitalocean") }
      env.delete("OPSD_MODULES_OFFLINE")
      fresh = catalog.resolve("digitalocean")
      refute_equal folder, fresh.fetch(:workspace_root).join("modules/digitalocean").to_s
      assert File.directory?(folder)
    end
  end

  def test_uses_local_workspace_when_provider_modules_are_present
    Dir.mktmpdir("opsd-workspace") do |workspace|
      provider_root = File.join(workspace, "modules", "digitalocean", "blueprints")
      FileUtils.mkdir_p(provider_root)

      catalog = OPSd::ModuleCatalog.new(workspace_root: workspace, cache_root: File.join(workspace, ".cache"))
      resolved = catalog.resolve("digitalocean")

      assert_equal workspace, resolved.fetch(:workspace_root).to_s
      assert_equal "local-workspace", resolved.fetch(:version)
    end
  end

  def test_uses_cached_release_when_only_provider_metadata_is_present_locally
    Dir.mktmpdir("opsd-workspace") do |workspace|
      FileUtils.mkdir_p(File.join(workspace, "modules", "digitalocean"))
      File.write(File.join(workspace, "modules", "digitalocean", "opsd.yaml"), <<~YAML)
        renderer:
          repo: local
          ref: local
        profiles:
          compute:
            droplet:
              - s-1vcpu-1gb
        addons:
          databases:
            - postgres
      YAML

      cached_blueprint_root = File.join(workspace, ".opsd", "cache", "releases", "digitalocean", "main", "modules", "digitalocean", "blueprints")
      FileUtils.mkdir_p(cached_blueprint_root)
      File.write(File.join(cached_blueprint_root, "kubernetes-foundation.yaml"), base_blueprint("Cached Release"))
      commit_cache(File.dirname(cached_blueprint_root), File.join(workspace, "unavailable-repository"))

      catalog = OPSd::ModuleCatalog.new(
        workspace_root: workspace,
        cache_root: File.join(workspace, ".opsd", "cache"),
        env: { "OPSD_MODULES_DIGITALOCEAN_REPO" => File.join(workspace, "unavailable-repository") }
      )
      resolved = catalog.resolve("digitalocean")

      assert_equal "main", resolved.fetch(:version)
      assert_equal File.join(workspace, ".opsd", "cache", "releases", "digitalocean", "main"), resolved.fetch(:workspace_root).to_s
    end
  end

  def test_offline_resolution_never_contacts_remote_or_creates_cache
    Dir.mktmpdir("opsd-offline-modules") do |workspace|
      catalog = OPSd::ModuleCatalog.new(workspace_root: workspace, env: { "OPSD_MODULES_OFFLINE" => "1" })
      def catalog.run_git!(_args)
        raise "Unexpected remote Git command"
      end

      error = assert_raises(RuntimeError) { catalog.resolve("digitalocean") }
      assert_includes error.message, "opsd modules sync"
      refute File.exist?(File.join(workspace, ".opsd"))

      lock = File.join(workspace, "opsd.lock.yaml")
      File.write(lock, YAML.dump("provider_modules" => {
        "provider" => "digitalocean", "repo" => "https://example.invalid/modules.git",
        "version" => "v1.0.0", "commit" => "a" * 40
      }))
      error = assert_raises(RuntimeError) { catalog.resolve("digitalocean", lockfile_path: lock) }
      assert_includes error.message, "Automatic downloads are disabled"
      refute File.exist?(File.join(workspace, ".opsd"))
    end
  end

  def test_offline_resolution_reuses_workspace_cache
    Dir.mktmpdir("opsd-offline-cache") do |workspace|
      release = File.join(workspace, ".opsd", "cache", "releases", "digitalocean", "main")
      FileUtils.mkdir_p(File.join(release, "modules", "digitalocean", "blueprints"))
      commit_cache(File.join(release, "modules", "digitalocean"))
      catalog = OPSd::ModuleCatalog.new(workspace_root: workspace, env: { "OPSD_MODULES_OFFLINE" => "1" })
      def catalog.run_git!(_args)
        raise "Unexpected remote Git command"
      end

      assert_equal release, catalog.resolve("digitalocean").fetch(:workspace_root).to_s
    end
  end

  def test_default_cache_root_is_scoped_to_workspace
    Dir.mktmpdir("opsd-workspace") do |workspace|
      catalog = OPSd::ModuleCatalog.new(workspace_root: workspace)

      assert_equal File.join(workspace, ".opsd", "cache"), catalog.send(:default_cache_root).to_s
    end
  end

  def test_resolve_without_lock_uses_latest_release_tag
    Dir.mktmpdir("opsd-module-catalog") do |root|
      remote_repo = File.join(root, "digitalocean-remote")
      workspace = File.join(root, "workspace")
      cache = File.join(root, "cache")

      create_tagged_remote_repo(remote_repo)
      FileUtils.mkdir_p(workspace)

      catalog = OPSd::ModuleCatalog.new(
        workspace_root: workspace,
        cache_root: cache,
        env: { "OPSD_MODULES_DIGITALOCEAN_REPO" => remote_repo }
      )

      resolved = catalog.resolve("digitalocean")

      assert_equal "v1.1.0", resolved.fetch(:version)
      assert_equal File.join(cache, "releases", "digitalocean"), resolved.fetch(:workspace_root).dirname.to_s
      assert File.file?(resolved.fetch(:workspace_root).join("modules/digitalocean/blueprints/kubernetes-foundation.yaml"))
    end
  end

  def test_resolve_without_lock_falls_back_to_cached_release_when_remote_is_unavailable
    Dir.mktmpdir("opsd-module-catalog") do |root|
      workspace = File.join(root, "workspace")
      cache = File.join(root, "cache")
      cached_release = File.join(cache, "releases", "digitalocean", "main", "modules", "digitalocean")

      FileUtils.mkdir_p(File.join(cached_release, "blueprints"))
      File.write(File.join(cached_release, "blueprints", "kubernetes-foundation.yaml"), base_blueprint("Cached Blueprint"))
      File.write(File.join(cached_release, "opsd.yaml"), <<~YAML)
        profiles:
          compute:
            droplet:
              - s-1vcpu-1gb
        addons:
          databases:
            - postgres
      YAML

      commit_cache(cached_release, File.join(root, "missing-remote"))
      catalog = OPSd::ModuleCatalog.new(
        workspace_root: workspace,
        cache_root: cache,
        env: { "OPSD_MODULES_DIGITALOCEAN_REPO" => File.join(root, "missing-remote") }
      )

      resolved = catalog.resolve("digitalocean")

      assert_equal "main", resolved.fetch(:version)
      assert_equal File.join(cache, "releases", "digitalocean", "main"), resolved.fetch(:workspace_root).to_s
      assert_includes File.read(File.join(cached_release, "blueprints", "kubernetes-foundation.yaml")), "Cached Blueprint"
    end
  end

  def test_resolve_with_lock_reuses_pinned_version
    Dir.mktmpdir("opsd-module-catalog") do |root|
      remote_repo = File.join(root, "digitalocean-remote")
      workspace = File.join(root, "workspace")
      cache = File.join(root, "cache")
      lock_path = File.join(root, "opsd.lock.yaml")

      create_tagged_remote_repo(remote_repo)
      FileUtils.mkdir_p(workspace)

      catalog = OPSd::ModuleCatalog.new(
        workspace_root: workspace,
        cache_root: cache,
        env: { "OPSD_MODULES_DIGITALOCEAN_REPO" => remote_repo }
      )

      initial = catalog.resolve("digitalocean")
      older_repo_root = File.join(cache, "releases", "digitalocean", "v1.0.0", "modules", "digitalocean")
      FileUtils.mkdir_p(File.dirname(older_repo_root))
      run!("git", "clone", "--branch", "v1.0.0", "--depth", "1", remote_repo, older_repo_root)
      older_commit = git_output("git", "-C", older_repo_root, "rev-parse", "HEAD").strip

      File.write(lock_path, YAML.dump(
        "provider_modules" => {
          "provider" => "digitalocean",
          "repo" => remote_repo,
          "version" => "v1.0.0",
          "commit" => older_commit
        }
      ))

      pinned = catalog.resolve("digitalocean", lockfile_path: lock_path)

      assert_equal "v1.1.0", initial.fetch(:version)
      assert_equal "v1.0.0", pinned.fetch(:version)
      assert_equal older_commit, pinned.fetch(:commit)
    end
  end

  def test_resolve_uses_verified_synchronized_tree_without_fetching
    Dir.mktmpdir("opsd-synced-module-") do |workspace|
      provider_root = File.join(workspace, "modules", "digitalocean")
      FileUtils.mkdir_p(provider_root)
      FileUtils.mkdir_p(File.dirname(File.join(provider_root, "blueprints", "kubernetes-foundation.yaml")))
      File.write(File.join(provider_root, "blueprints", "kubernetes-foundation.yaml"), base_blueprint("Synced"))
      catalog = OPSd::ModuleCatalog.new(workspace_root: workspace, cache_root: File.join(workspace, ".cache"))
      commit = "a" * 40
      lock_path = File.join(workspace, "opsd.lock.yaml")
      File.write(lock_path, YAML.dump(
        "provider_modules" => {
          "provider" => "digitalocean",
          "repo" => "https://github.com/opsd-io/modules-digitalocean.git",
          "version" => "v1.0.0",
          "commit" => commit,
          "tree_sha256" => catalog.send(:tree_digest, provider_root)
        }
      ))

      resolved = catalog.resolve("digitalocean", lockfile_path: lock_path)
      assert_equal workspace, resolved.fetch(:workspace_root).to_s
      assert_equal commit, resolved.fetch(:commit)
      assert_equal "v1.0.0", resolved.fetch(:version)

      # A usable but unrelated cache must not mask a failed integrity check.
      FileUtils.mkdir_p(File.join(workspace, ".cache/releases/digitalocean/main/modules/digitalocean/blueprints"))
      File.write(File.join(provider_root, "modified.tf"), "# drift\n")
      error = assert_raises(RuntimeError) { catalog.resolve("digitalocean", lockfile_path: lock_path) }
      assert_includes error.message, "Synchronized modules changed"
    end
  end

  def test_resolve_with_local_workspace_lock_reuses_local_workspace
    Dir.mktmpdir("opsd-module-catalog") do |root|
      workspace = File.join(root, "workspace")
      provider_root = File.join(workspace, "modules", "digitalocean")
      lock_path = File.join(root, "opsd.lock.yaml")

      FileUtils.mkdir_p(File.join(provider_root, "blueprints"))
      File.write(File.join(provider_root, "blueprints", "kubernetes-foundation.yaml"), base_blueprint("Workspace Blueprint"))

      run!("git", "init", provider_root)
      run!("git", "-C", provider_root, "config", "user.name", "OPSd Test")
      run!("git", "-C", provider_root, "config", "user.email", "opsd@example.com")
      run!("git", "-C", provider_root, "add", ".")
      run!("git", "-C", provider_root, "commit", "-m", "workspace")
      commit = git_output("git", "-C", provider_root, "rev-parse", "HEAD").strip

      File.write(lock_path, YAML.dump(
        "provider_modules" => {
          "provider" => "digitalocean",
          "repo" => "local-workspace",
          "version" => "local-workspace",
          "commit" => commit
        }
      ))

      catalog = OPSd::ModuleCatalog.new(workspace_root: workspace, cache_root: File.join(root, "cache"))
      resolved = catalog.resolve("digitalocean", lockfile_path: lock_path)

      assert_equal workspace, resolved.fetch(:workspace_root).to_s
      assert_includes %w[main master], resolved.fetch(:version)
      assert_equal commit, resolved.fetch(:commit)
    end
  end

  def test_resolve_without_lock_honors_explicit_repo_ref
    Dir.mktmpdir("opsd-module-catalog") do |root|
      remote_repo = File.join(root, "digitalocean-remote")
      workspace = File.join(root, "workspace")
      cache = File.join(root, "cache")

      create_tagged_remote_repo(remote_repo)
      FileUtils.mkdir_p(workspace)
      run!("git", "-C", remote_repo, "branch", "-M", "main")

      File.write(File.join(remote_repo, "blueprints", "kubernetes-foundation.yaml"), base_blueprint("Main Branch Blueprint"))
      run!("git", "-C", remote_repo, "add", ".")
      run!("git", "-C", remote_repo, "commit", "-m", "main branch only")

      catalog = OPSd::ModuleCatalog.new(
        workspace_root: workspace,
        cache_root: cache,
        env: {
          "OPSD_MODULES_DIGITALOCEAN_REPO" => remote_repo,
          "OPSD_MODULES_DIGITALOCEAN_REF" => "main"
        }
      )

      resolved = catalog.resolve("digitalocean")

      assert_equal "main", resolved.fetch(:version)
      assert_equal File.join(cache, "releases", "digitalocean"), resolved.fetch(:workspace_root).dirname.to_s
      assert_includes File.read(resolved.fetch(:workspace_root).join("modules/digitalocean/blueprints/kubernetes-foundation.yaml")), "Main Branch Blueprint"
    end
  end

  def test_resolve_without_tags_falls_back_to_main_branch
    Dir.mktmpdir("opsd-module-catalog") do |root|
      remote_repo = File.join(root, "digitalocean-remote")
      workspace = File.join(root, "workspace")
      cache = File.join(root, "cache")

      create_untagged_remote_repo(remote_repo)
      FileUtils.mkdir_p(workspace)

      catalog = OPSd::ModuleCatalog.new(
        workspace_root: workspace,
        cache_root: cache,
        env: { "OPSD_MODULES_DIGITALOCEAN_REPO" => remote_repo }
      )

      resolved = catalog.resolve("digitalocean")

      assert_equal "main", resolved.fetch(:version)
      assert_equal File.join(cache, "releases", "digitalocean"), resolved.fetch(:workspace_root).dirname.to_s
      assert_includes File.read(resolved.fetch(:workspace_root).join("modules/digitalocean/blueprints/kubernetes-foundation.yaml")), "Main Only Blueprint"
    end
  end

  private

  def commit_cache(path, repo = OPSd::ModuleCatalog::DEFAULT_REPOS.fetch("digitalocean"))
    run!("git", "init", "-b", "main", path)
    run!("git", "-C", path, "remote", "add", "origin", repo)
    run!("git", "-C", path, "add", ".")
    run!("git", "-C", path, "-c", "user.name=OPSd Test", "-c", "user.email=test@example.com",
         "commit", "--allow-empty", "-m", "cache fixture")
  end

  def create_tagged_remote_repo(path)
    FileUtils.mkdir_p(File.join(path, "blueprints"))
    File.write(File.join(path, "blueprints", "kubernetes-foundation.yaml"), base_blueprint("Managed Runtime"))

    run!("git", "init", path)
    run!("git", "-C", path, "config", "user.name", "OPSd Test")
    run!("git", "-C", path, "config", "user.email", "opsd@example.com")
    run!("git", "-C", path, "add", ".")
    run!("git", "-C", path, "commit", "-m", "v1.0.0")
    run!("git", "-C", path, "tag", "v1.0.0")

    File.write(File.join(path, "blueprints", "kubernetes-foundation.yaml"), base_blueprint("Managed Runtime Updated"))
    run!("git", "-C", path, "add", ".")
    run!("git", "-C", path, "commit", "-m", "v1.1.0")
    run!("git", "-C", path, "tag", "v1.1.0")
  end

  def base_blueprint(title)
    <<~YAML
      id: kubernetes-foundation
      title: Backend API
      variants:
        - id: managed
          title: #{title}
    YAML
  end

  def create_untagged_remote_repo(path)
    FileUtils.mkdir_p(File.join(path, "blueprints"))
    File.write(File.join(path, "blueprints", "kubernetes-foundation.yaml"), base_blueprint("Main Only Blueprint"))

    run!("git", "init", path)
    run!("git", "-C", path, "config", "user.name", "OPSd Test")
    run!("git", "-C", path, "config", "user.email", "opsd@example.com")
    run!("git", "-C", path, "add", ".")
    run!("git", "-C", path, "commit", "-m", "initial main")
    run!("git", "-C", path, "branch", "-M", "main")
  end

  def git_output(*command)
    `#{command.map { |part| Shellwords.escape(part) }.join(" ")}`
  end

  def run!(*command)
    success = system(*command, out: File::NULL, err: File::NULL)
    return if success

    raise "Command failed: #{command.join(' ')}"
  end
end
