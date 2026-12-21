# frozen_string_literal: true

require "fileutils"
require "digest"
require "open3"
require "pathname"
require "rubygems"
require "time"
require "yaml"

require_relative "version"
require_relative "module_lock"
require_relative "manifest"
require_relative "contract_store"

module OPSd
  class ModuleCatalog
    class InvalidCache < RuntimeError; end

    DEFAULT_REPOS = {
      "digitalocean" => "https://github.com/opsd-io/modules-digitalocean.git"
    }.freeze

    def initialize(workspace_root:, cache_root: nil, env: ENV, contract_store: nil)
      @workspace_root = Pathname(workspace_root).expand_path
      @env = env
      @cache_root = Pathname(cache_root || default_cache_root).expand_path
      @contract_store = contract_store
    end

    def workspace_root_for(provider)
      resolve(provider)[:workspace_root]
    end

    # Read-only discovery for MCP resources and catalog views.
    def cached_provider_root(provider)
      selected = resolve_cached_release(provider, requested_ref: repo_ref_for(provider))
      selected&.fetch(:workspace_root)&.join("modules", provider)
    end

    def provider_supported?(provider)
      return false unless supported_provider_names.include?(provider.to_s)

      provider_status(provider) != "placeholder"
    end

    def supported_provider_names
      names = if @contract_store
                @contract_store.provider_names
              else
                DEFAULT_REPOS.keys
              end

      names.sort
    end

    def resolve(provider, lockfile_path: nil, origin: nil)
      raise "Provider #{provider} is not supported yet." unless provider_supported?(provider)

      lock = ModuleLock.read(Pathname(lockfile_path)) if lockfile_path
      locked = ModuleLock.provider_pin!(lock, provider:, origin:, allow_preview: true) if lock
      unless locked.nil?
        if locked.key?("tree_sha256")
          return resolve_synced_workspace(provider, locked)
        end

        if local_workspace_lock?(locked)
          return resolve_local_workspace(
            provider,
            expected_commit: locked.fetch("commit"),
            expected_repo: locked.fetch("repo"),
            expected_version: locked.fetch("version")
          )
        end

        return resolve_remote_release(provider, repo_url: locked.fetch("repo"), version: locked.fetch("version"), expected_commit: locked.fetch("commit"))
      end

      return resolve_local_workspace(provider) if local_provider_root(provider).join("blueprints").directory?

      requested_ref = repo_ref_for(provider)
      if offline?
        return resolve_cached_release(provider, requested_ref: requested_ref) || raise(missing_modules_message(provider, requested_ref))
      end

      repo_url = repo_url_for(provider)

      if repo_url
        version = requested_ref.nil? || requested_ref.empty? ? default_remote_ref(repo_url) : requested_ref
        return resolve_remote_release(provider, repo_url: repo_url, version: version)
      end

      resolve_cached_release(provider, requested_ref: requested_ref) || raise("Provider #{provider} is not supported yet.")
    rescue InvalidCache
      raise
    rescue StandardError => e
      # A cache fallback must never bypass a failed lock or synchronized tree check.
      raise e if offline? || (lockfile_path && (File.file?(lockfile_path) || File.symlink?(lockfile_path)))

      cached = resolve_cached_release(provider, requested_ref: requested_ref)
      return cached unless cached.nil?

      raise e
    end

    def resolve_for_init(provider, destination)
      path = ModuleLock.path_for(destination, workspace_root: @workspace_root)
      resolution = resolve(provider, lockfile_path: ModuleLock.synchronized?(path) ? path : nil)
      unless Manifest::GIT_COMMIT_PATTERN.match?(resolution.fetch(:commit).to_s)
        raise "Cannot establish module provenance for #{provider}. Restore opsd.lock.yaml or use a provider Git checkout."
      end

      resolution
    end

    def repo_url_for(provider)
      @env["OPSD_MODULES_#{provider.upcase}_REPO"] || DEFAULT_REPOS[provider]
    end

    def repo_ref_for(provider)
      @env["OPSD_MODULES_#{provider.upcase}_REF"]
    end

    def lock_data_for(resolution)
      {
        "provider_modules" => {
          "provider" => resolution.fetch(:provider),
          "repo" => resolution.fetch(:repo),
          "version" => resolution.fetch(:version),
          "commit" => resolution.fetch(:commit),
          "resolved_at" => resolution.fetch(:resolved_at)
        },
        "opsd_cli" => {
          "version" => OPSd::VERSION
        }
      }
    end

    def write_lock(path, resolution)
      lock_path = Pathname(path)
      lock_path.dirname.mkpath
      lock_path.write(YAML.dump(lock_data_for(resolution)))
    end

  private

    def offline?
      @env["OPSD_MODULES_OFFLINE"] == "1"
    end

    def missing_modules_message(provider, version = nil)
      target = version.to_s.empty? ? provider : "#{provider} at #{version}"
      "Provider modules for #{target} are unavailable in #{@workspace_root}. " \
        "Cache entries without a matching Git origin and ref require an online refresh. Automatic downloads are disabled; prepare this workspace with `opsd modules sync <manifest.yaml>` first."
    end

    def provider_status(provider)
      return "reference" unless @contract_store

      @contract_store.provider_status(provider) || "reference"
    end

    def resolve_local_workspace(provider, expected_commit: nil, expected_repo: nil, expected_version: nil)
      provider_root = local_provider_root(provider)
      raise "Locked local workspace modules not found for provider=#{provider} at #{provider_root}" unless provider_root.directory?

      repo = normalize_repo_url(try_git(provider_root, "remote", "get-url", "origin").to_s.strip)
      repo = "local-workspace" if repo.empty?

      version = try_git(provider_root, "describe", "--tags", "--exact-match").to_s.strip
      version = try_git(provider_root, "symbolic-ref", "--short", "HEAD").to_s.strip if version.empty?
      version = "local-workspace" if version.empty?

      commit = try_git(provider_root, "rev-parse", "HEAD").to_s.strip
      commit = "unknown" if commit.empty?

      normalized_expected_repo = normalize_repo_url(expected_repo)

      if expected_repo && normalized_expected_repo != "local-workspace" && normalized_expected_repo != repo
        raise "Locked module repo mismatch for provider=#{provider}. Expected #{expected_repo}, got #{repo}."
      end

      if expected_version && expected_version != "local-workspace" && expected_version != version
        raise "Locked module version mismatch for provider=#{provider}. Expected #{expected_version}, got #{version}."
      end

      if expected_commit && expected_commit != "unknown" && commit != "unknown" && expected_commit != commit
        raise "Locked module commit mismatch for provider=#{provider}. Expected #{expected_commit}, got #{commit}."
      end

      {
        provider: provider,
        repo: repo,
        version: version,
        commit: commit,
        resolved_at: Time.now.utc.iso8601,
        workspace_root: @workspace_root
      }
    end

    def resolve_synced_workspace(provider, pin)
      provider_root = local_provider_root(provider)
      raise "Synchronized modules are missing for provider=#{provider}; run `opsd modules sync` first." unless provider_root.directory?

      actual_tree = tree_digest(provider_root)
      unless actual_tree == pin.fetch("tree_sha256")
        raise "Synchronized modules changed for provider=#{provider}; restore the pinned tree or explicitly run `opsd modules sync --update`."
      end

      if pin["repo"] == "local-workspace"
        raise "Invalid synchronized provider revision in opsd.lock.yaml. Restore the original lock or run `opsd modules sync --update`."
      end

      {
        provider: provider,
        repo: pin.fetch("repo"),
        version: pin.fetch("version"),
        commit: pin.fetch("commit"),
        resolved_at: pin.fetch("resolved_at", Time.now.utc.iso8601),
        workspace_root: @workspace_root,
        synced: true
      }
    end

    def tree_digest(root)
      base = Pathname(root)
      entries = base.glob("**/*", File::FNM_DOTMATCH).select(&:file?).sort
      digest = Digest::SHA256.new
      entries.each do |path|
        digest.update(path.relative_path_from(base).to_s)
        digest.update("\0")
        digest.update(Digest::SHA256.file(path).digest)
      end
      digest.hexdigest
    end

    def resolve_remote_release(provider, repo_url:, version:, expected_commit: nil)
      workspace_root = release_workspace_root(provider, repo_url, version)
      repo_root = workspace_root.join("modules", provider)

      if offline? && !repo_root.directory?
        raise missing_modules_message(provider, version)
      end
      sync_remote_release!(provider, repo_url, version, repo_root)
      commit = verified_release_commit(provider, repo_url, version, workspace_root)

      if expected_commit && commit != expected_commit
        raise "Locked module commit mismatch for provider=#{provider}. Expected #{expected_commit}, got #{commit}."
      end

      {
        provider: provider,
        repo: normalize_repo_url(repo_url),
        version: version,
        commit: commit,
        resolved_at: Time.now.utc.iso8601,
        workspace_root: workspace_root
      }
    end

    def sync_remote_release!(provider, repo_url, version, repo_root)
      return if repo_root.directory?

      modules_root = repo_root.dirname
      FileUtils.mkdir_p(modules_root)

      temp_root = modules_root.join(".#{provider}-#{Process.pid}-#{Time.now.to_i}")
      FileUtils.rm_rf(temp_root)

      begin
        if version.match?(/\A[0-9a-f]{40}\z/i)
          run_git!(["clone", "--no-checkout", "--depth", "1", repo_url, temp_root.to_s])
          run_git!(["-C", temp_root.to_s, "fetch", "--depth", "1", "origin", version])
          run_git!(["-C", temp_root.to_s, "checkout", "--detach", "FETCH_HEAD"])
        else
          run_git!(["clone", "--branch", version, "--depth", "1", "--", repo_url, temp_root.to_s])
        end
        run_git!(["-C", temp_root.to_s, "config", "--local", "opsd.releaseRef", version])
        run_git!(["-C", temp_root.to_s, "config", "--local", "opsd.releaseCommit", try_git(temp_root, "rev-parse", "HEAD").strip])
        FileUtils.mv(temp_root, repo_root)
      ensure
        FileUtils.rm_rf(temp_root)
      end
    end

    def default_remote_ref(repo_url)
      latest_release_version(repo_url) || default_branch(repo_url)
    end

    def latest_release_version(repo_url)
      tags = run_git!(["ls-remote", "--tags", "--refs", repo_url]).lines.filter_map do |line|
        _sha, ref = line.strip.split(/\s+/, 2)
        next nil if ref.nil?

        ref.delete_prefix("refs/tags/")
      end

      return nil if tags.empty?

      semver_tags = tags.filter_map do |tag|
        normalized = tag.delete_prefix("v")
        next nil unless normalized.match?(/\A\d+(?:\.\d+)*(?:[-+][0-9A-Za-z.-]+)?\z/)

        [Gem::Version.new(normalized), tag]
      end

      return semver_tags.max_by(&:first).last unless semver_tags.empty?

      tags.sort.last
    end

    def default_branch(repo_url)
      ref = run_git!(["ls-remote", "--symref", repo_url, "HEAD"]).lines.find do |line|
        line.start_with?("ref:")
      end

      branch = ref&.split&.[](1)&.delete_prefix("refs/heads/")
      return branch unless branch.nil? || branch.empty?

      "main"
    rescue StandardError
      "main"
    end

    def local_workspace_lock?(provider_modules)
      provider_modules["repo"] == "local-workspace" || provider_modules["version"] == "local-workspace"
    end

    def local_provider_root(provider)
      @workspace_root.join("modules", provider)
    end

    def release_key(provider, repo, ref)
      identity = [provider, normalize_repo_url(repo), ref].join("\0")
      "@#{Digest::SHA256.hexdigest(identity)}"
    end

    def release_workspace_root(provider, repo, ref)
      releases = @cache_root.join("releases", provider)
      current = releases.join(release_key(provider, repo, ref))
      return current if current.join("modules", provider).directory?

      # Never infer the original ref solely from a lossy pre-0.5.1 path.
      name = ref.gsub(/[^A-Za-z0-9._-]+/, "-")
      return current if ["", ".", ".."].include?(name) || name.bytesize > 255

      legacy = releases.join(name)
      root = legacy.join("modules", provider)
      return legacy if cached_origin?(root, repo) && legacy_ref?(root, ref)

      current
    end

    def cached_origin?(root, repo)
      # Read the stored URL rather than a local insteadOf mirror expansion.
      origin = try_git(root, "config", "--local", "--get", "remote.origin.url").to_s.strip
      !origin.empty? && normalize_repo_url(origin) == normalize_repo_url(repo)
    end

    def legacy_ref?(root, ref)
      head = try_git(root, "rev-parse", "--verify", "HEAD").to_s.strip
      return false if head.empty?
      return true if head == ref

      branch = try_git(root, "symbolic-ref", "--short", "-q", "HEAD")
      return branch.strip == ref if branch

      try_git(root, "rev-parse", "--verify", "refs/tags/#{ref}^{commit}").to_s.strip == head
    end

    def verified_release_commit(provider, repo, ref, workspace)
      root = workspace.join("modules", provider)
      commit = verified_cache_commit(root)
      return commit unless workspace.basename.to_s == release_key(provider, repo, ref)

      stored_ref = try_git(root, "config", "--local", "--get", "opsd.releaseRef").to_s.strip
      stored_sha = try_git(root, "config", "--local", "--get", "opsd.releaseCommit").to_s.strip
      return commit if cached_origin?(root, repo) && stored_ref == ref && stored_sha == commit

      raise InvalidCache, "Cached provider identity mismatch at #{root}. Save edits, move this checkout aside and retry online."
    end

    def resolve_cached_release(provider, requested_ref: nil)
      repo = normalize_repo_url(repo_url_for(provider))
      version = requested_ref.to_s.empty? ? discover_cached_ref(provider, repo) : requested_ref
      return nil unless version

      workspace = release_workspace_root(provider, repo, version)
      return nil unless workspace.join("modules", provider).directory?

      { provider:, repo:, version:, workspace_root: workspace, resolved_at: Time.now.utc.iso8601,
        commit: verified_release_commit(provider, repo, version, workspace) }
    end

    def discover_cached_ref(provider, repo)
      releases = @cache_root.join("releases", provider)
      return unless releases.directory?

      refs = releases.children.filter_map do |workspace|
        root = workspace.join("modules", provider)
        next unless cached_origin?(root, repo)

        ref = try_git(root, "config", "--local", "--get", "opsd.releaseRef")&.strip || workspace.basename.to_s
        ref if release_workspace_root(provider, repo, ref) == workspace
      end
      refs.include?("main") ? "main" : refs.max
    end

    def verified_cache_commit(root)
      commit = try_git(root, "rev-parse", "--verify", "HEAD^{commit}").to_s.strip
      # Include ignored files because blueprint discovery reads the filesystem.
      # Disable index writes and reject flags that can hide local modifications.
      status = try_git(root, "--no-optional-locks", "-c", "core.fsmonitor=false", "status",
                       "--porcelain=v1", "--ignored", "--untracked-files=all")
      tracked = try_git(root, "ls-files", "-v", "-z")
      return commit if Manifest::GIT_COMMIT_PATTERN.match?(commit) && status == "" &&
                       tracked && tracked.each_line("\0").all? { |file| file.start_with?("H ") }

      raise InvalidCache, "Cached provider modules at #{root} have changed or cannot be verified. " \
                          "Save your edits and move the checkout aside, then retry online to restore the release."
    end

    def normalize_repo_url(repo)
      repo = repo.to_s
      return repo if repo.empty?

      return File.expand_path(repo) if repo.start_with?("./", "../", "/")

      repo.sub(/\Agit@gitlab\.com:/, "https://gitlab.com/")
    end

    def run_git!(args)
      stdout, stderr, status = Open3.capture3("git", *args)
      return stdout if status.success?

      message = stderr.to_s.strip
      message = stdout.to_s.strip if message.empty?
      raise "Failed to sync provider modules: #{message}"
    rescue Errno::ENOENT
      raise "Failed to sync provider modules: git is not installed or not available in PATH"
    end

    def try_git(root, *args)
      # Git otherwise walks up from an unpacked module to the client's repo.
      return unless root.join(".git").exist?

      env = { "GIT_DIR" => nil, "GIT_WORK_TREE" => nil, "GIT_COMMON_DIR" => nil, "GIT_INDEX_FILE" => nil }
      stdout, _stderr, status = Open3.capture3(env, "git", "-C", root.to_s, "--git-dir=.git", *args)
      return stdout if status.success?

      nil
    rescue Errno::ENOENT
      nil
    end

    def default_cache_root
      @workspace_root.join(".opsd", "cache")
    end
  end
end
