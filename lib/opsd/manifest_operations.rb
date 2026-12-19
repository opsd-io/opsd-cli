# frozen_string_literal: true

require "shellwords"
require "stringio"
require "yaml"

require_relative "contract_store"
require_relative "manifest"
require_relative "manifest_yaml"
require_relative "manifest_capabilities_validator"
require_relative "module_catalog"
require_relative "modules_synchronizer"
require_relative "provider_catalog_store"
require_relative "renderer"
require_relative "render_lock"
require_relative "template_store"

module OPSd
  class ManifestOperations
    RenderResult = Data.define(:scenario_id, :resolution, :lock_path)

    def initialize(app_root:, workspace_root:, provider:, env: ENV, output: StringIO.new,
                   contract_store: nil, module_catalog: nil)
      @app_root = Pathname(app_root)
      @workspace = Pathname(workspace_root)
      @provider = provider
      @env = env
      @output = output
      @contract = contract_store || ContractStore.new(app_root: @app_root)
      @catalog = module_catalog || ModuleCatalog.new(workspace_root: @workspace, env:, contract_store: @contract)
    end

    def load_manifest(path)
      data = ManifestYaml.load_file(path)
      provider = data["spec"]["provider"] if data.is_a?(Hash) && data["spec"].is_a?(Hash)
      providers = @contract.active_provider_names
      profiles = profile_catalog(provider) if providers.include?(provider)
      Manifest.new(data, source_path: path, profile_catalog: profiles, supported_providers: providers)
    rescue Errno::ENOENT
      raise "Manifest file not found: #{path}"
    rescue Psych::SyntaxError => e
      raise "YAML syntax error in #{path}: #{e.message}"
    end

    def validate(manifest_path:, platform: false, offline: false)
      raise "The --offline option requires --platform." if offline && !platform

      manifest = validated_manifest(manifest_path)
      if platform
        raise "Platform validation is supported for Kubernetes manifests only." unless manifest.family == "kubernetes"

        require_relative "platform_validator"
        verify_modules(manifest_path)
        path = lock_path(manifest_path)
        resolution = @catalog.resolve(manifest.provider, lockfile_path: path, origin: manifest.origin["modules"])
        PlatformValidator.new(workspace_root: @workspace, app_root: @app_root, env: @env, stdout: @output).validate(
          manifest:, manifest_path:, module_resolution: resolution, offline:,
          module_lock: render_lock(ModuleLock.read(path), @catalog.lock_data_for(resolution))
        )
      else
        path = lock_path(manifest_path)
        @catalog.resolve(manifest.provider, lockfile_path: path, origin: manifest.origin["modules"]) if ModuleLock.synchronized?(path)
        verify_destroy_protection!(manifest, manifest_path)
      end
      manifest
    end

    def verify_destroy_protection!(manifest, manifest_path)
      protection = DestroyProtection.new(manifest)
      return if protection.requests.empty?

      resolution = @catalog.resolve(manifest.provider, lockfile_path: lock_path(manifest_path))
      protection.verify!(resolution.fetch(:workspace_root), source: resolution)
    end

    def render(manifest_path:, output_dir:, include_platform: false)
      manifest = validated_manifest(manifest_path)
      path = lock_path(manifest_path)
      if include_platform
        raise "The --include-platform option is supported for Kubernetes manifests only." unless manifest.family == "kubernetes"
        unless path.file?
          raise "Kubernetes rendering requires a pinned opsd.lock.yaml; run `opsd modules sync #{Shellwords.escape(manifest_path.to_s)}` first."
        end
        verify_modules(manifest_path)
      end

      resolution = @catalog.resolve(manifest.provider, lockfile_path: path, origin: manifest.origin["modules"])
      generated = @catalog.lock_data_for(resolution)
      existing = ModuleLock.read(path)
      ModuleLock.provider_pin!(generated, provider: manifest.provider, origin: manifest.origin["modules"], allow_preview: true)
      module_lock = render_lock(existing, generated)
      workspace_lock = include_platform ? existing : updated_lock(existing, generated, resolution)
      renderer = Renderer.new(app_root: @app_root, workspace_root: resolution.fetch(:workspace_root))
      scenario_id = renderer.render(
        manifest, output_dir, module_lock:, source_lock: workspace_lock,
        lock_update: RenderLock.new(path, previous: existing, updated: workspace_lock),
        module_source: render_source(resolution, include_platform)
      ) do |stage|
        if include_platform
          require_relative "platform_renderer"
          PlatformRenderer.new(workspace_root: @workspace, env: @env, stdout: @output).render(
            manifest:, rendered_dir: stage, module_lock:
          )
        end
      end
      RenderResult.new(scenario_id:, resolution:, lock_path: path)
    end

    private

    def render_source(resolution, include_platform)
      return resolution if include_platform
      return resolution.merge(synced: true) if resolution[:repo] == "local-workspace"
      return resolution unless resolution[:synced]

      # Standard renders must remain portable even when built from a local
      # archive. Preserve the release tag in the lock, pin Git sources by SHA.
      resolution.merge(synced: false, version: resolution.fetch(:commit))
    end

    def validated_manifest(path)
      manifest = load_manifest(path)
      manifest.validate!
      raise "No profile selected. Use `opsd config profile use <profile>` or set OPSD_PROFILE to a profile with a provider configured." unless @provider

      templates = TemplateStore.new(app_root: @app_root, workspace_root: @catalog.workspace_root_for(@provider), contract_store: @contract)
      ManifestCapabilitiesValidator.new(template_store: templates, provider: @provider).validate!(manifest)
      warning = manifest.doks_count_warning
      @output.puts "Warning: #{warning}" if warning
      manifest
    end

    def profile_catalog(provider)
      ProviderCatalogStore.new(workspace_root: @workspace).profile_catalog(provider)
    rescue RuntimeError => e
      raise unless e.message.start_with?("Provider metadata not found for #{provider}:")

      ProviderCatalogStore.new(workspace_root: @catalog.workspace_root_for(@provider || provider)).profile_catalog(provider)
    end

    def lock_path(path)
      ModuleLock.path_for(path, workspace_root: @workspace)
    end

    def verify_modules(manifest_path)
      ModulesSynchronizer.new(workspace_root: @workspace, env: @env, module_catalog: @catalog).verify(manifest_path:)
    end

    # Rendered artifacts retain the exact provider pin. Only the workspace
    # lock refreshes resolution metadata for synchronized module trees.
    def render_lock(existing, generated)
      return generated unless existing

      fields = ["provider", *ModuleLock::REVISION_FIELDS]
      unless existing.fetch("provider_modules").slice(*fields) == generated.fetch("provider_modules").slice(*fields)
        raise "Resolved provider modules disagree with opsd.lock.yaml"
      end
      existing.merge(generated) { |key, old, current| key == "provider_modules" ? old : current }
    end

    def updated_lock(existing, generated, resolution)
      return generated unless existing

      # Resolving an identical pin a second time must not look like a change
      # to the inputs of every previous render in this workspace.
      previous = existing["provider_modules"]
      current = generated.fetch("provider_modules")
      pin = current.except("resolved_at")
      if previous.is_a?(Hash) && previous["resolved_at"] && previous.slice(*pin.keys) == pin
        generated = generated.merge("provider_modules" => current.merge("resolved_at" => previous["resolved_at"]))
      end
      return generated unless existing.key?("kubernetes_modules") || resolution[:synced]

      existing.merge(generated) { |key, old, updated| key == "provider_modules" ? old.merge(updated) : updated }
    end
  end
end
