# frozen_string_literal: true

require "pathname"
require "json"
require "shellwords"
require "open3"
require "yaml"
require "fileutils"

require_relative "manifest"
require_relative "kubernetes_module"
require_relative "template_store"
require_relative "blueprint_manifest"
require_relative "manifest_editor"
require_relative "config_store"
require_relative "contract_store"
require_relative "config_verifier"
require_relative "plan_verifier"
require_relative "lifecycle_verifier"
require_relative "manifest_capabilities_validator"
require_relative "provider_catalog_store"
require_relative "version"

require_relative "cli/blueprints"
require_relative "cli/completion"
require_relative "cli/mutations"
require_relative "cli/profiles"
require_relative "cli/verification"

module OPSd
  # Keep the platform and packaging dependencies off the help and completion paths.
  autoload :BlueprintWizard, File.expand_path("blueprint_wizard", __dir__)
  autoload :ExitPackExporter, File.expand_path("exit_pack_exporter", __dir__)
  autoload :KubernetesBootstrap, File.expand_path("kubernetes_bootstrap", __dir__)
  autoload :ModuleCatalog, File.expand_path("module_catalog", __dir__)
  autoload :ModulesSynchronizer, File.expand_path("modules_synchronizer", __dir__)
  autoload :PlatformRenderer, File.expand_path("platform_renderer", __dir__)
  autoload :PlatformValidator, File.expand_path("platform_validator", __dir__)
  autoload :Renderer, File.expand_path("renderer", __dir__)
  autoload :ShellCompletion, File.expand_path("shell_completion", __dir__)

  class CLI
    include Blueprints
    include Completion
    include Mutations
    include Profiles
    include Verification

    def self.run(argv)
      new(argv).run
    end

    def initialize(argv)
      @argv = argv.dup
      @app_root = Pathname(ENV.fetch("OPSD_APP_ROOT", Pathname(__dir__).join("../..").realpath.to_s)).expand_path
      @workspace = Pathname(ENV.fetch("OPSD_WORKSPACE_ROOT", @app_root.to_s)).expand_path
    end

    def run
      command = @argv.shift

      case command
      when nil, "--help", "-h"
        puts usage
      when "help"
        run_help
      when "version", "--version", "-v"
        puts OPSd::VERSION
      when "completion"
        run_completion
      when "config"
        run_config
      when "list"
        run_list
      when "describe"
        run_describe
      when "init"
        run_init
      when "validate"
        run_validate
      when "verify"
        run_verify
      when "diff"
        run_diff
      when "render"
        run_render
      when "modules"
        run_modules
      when "bootstrap"
        run_bootstrap
      when "export"
        run_export
      when *Mutations::TARGETS.keys
        run_mutation(command)
      when "blueprints"
        print_blueprints
      else
        puts usage
        exit(1)
      end
    rescue OPSd::Manifest::ValidationError => e
      warn "Validation failed:"
      e.errors.each { |error| warn "- #{error}" }
      exit 1
    rescue OPSd::ConfigVerifier::VerificationError => e
      warn "Config verification failed: #{e.manifest_path}" if e.manifest_path
      warn "Config verification failed" if e.manifest_path.nil?
      print_verification_findings(e.findings)
      exit 1
    rescue OPSd::PlanVerifier::VerificationError => e
      warn "Plan verification failed: #{e.plan_path}" if e.plan_path
      warn "Plan verification failed" if e.plan_path.nil?
      print_verification_findings(e.findings, show_address: true)
      exit 1
    rescue OPSd::LifecycleVerifier::VerificationError => e
      warn "Lifecycle verification failed: #{e.lifecycle_path}" if e.lifecycle_path
      warn "Lifecycle verification failed" if e.lifecycle_path.nil?
      print_verification_findings(e.findings)
      exit 1
    rescue StandardError => e
      warn e.message
      exit 1
    end

    private

    def run_help
      topic = @argv.shift

      case topic
      when nil, "--help", "-h"
        puts usage
      when "version"
        puts version_usage
      when "completion"
        if @argv.first == "install"
          @argv.shift
          puts completion_install_usage
        else
          puts completion_usage
        end
      when "config"
        if @argv.first == "profile"
          @argv.shift
          if @argv.first == "use"
            @argv.shift
            puts config_profile_use_usage
          elsif @argv.first == "current"
            @argv.shift
            puts config_profile_current_usage
          else
            puts config_profile_usage
          end
        else
          puts config_usage
        end
      when "list", "blueprints"
        puts list_usage
      when "describe"
        puts describe_usage
      when "init"
        puts init_usage
      when "validate"
        puts validate_usage
      when "verify"
        puts verify_usage
      when "diff"
        puts diff_usage
      when "render"
        puts render_usage
      when "modules"
        puts modules_usage
      when "bootstrap"
        puts bootstrap_usage
      when "export"
        puts export_usage
      when "add"
        puts add_usage
      when "resize"
        puts resize_usage
      when "scale"
        puts scale_usage
      when "attach"
        puts attach_usage
      when "detach"
        puts detach_usage
      when "remove"
        puts remove_usage
      else
        puts usage
      end
    end

    def run_validate
      subject = @argv.shift

      case subject
      when nil, "--help", "-h", "help"
        puts validate_usage
        return
      when "manifest"
        manifest_path = @argv.shift
      when "module"
        return run_validate_module
      else
        manifest_path = subject
      end

      return puts(validate_usage) if manifest_path.nil? || help_flag?(manifest_path) || help_requested?

      manifest = load_manifest(manifest_path)
      manifest.validate!
      capability_validator.validate!(manifest)

      platform = @argv.delete("--platform")
      offline = @argv.delete("--offline")
      raise "Usage: opsd validate manifest <manifest.yaml> [--platform [--offline]]" unless @argv.empty?
      raise "The --offline option requires --platform." if offline && !platform
      if platform
        raise "Platform validation is supported for Kubernetes manifests only." unless manifest.family == "kubernetes"

        lock_path = Pathname(lock_path_for_manifest(manifest_path))
        ModulesSynchronizer.new(workspace_root: @workspace, env: ENV, module_catalog: module_catalog).verify(manifest_path:)
        existing_lock = YAML.load_file(lock_path)
        resolution = module_catalog.resolve(manifest.provider, lockfile_path: lock_path)
        module_lock = existing_lock.merge(module_catalog.lock_data_for(resolution)) do |key, existing, generated|
          key == "provider_modules" ? existing : generated
        end
        PlatformValidator.new(workspace_root: @workspace, app_root: @app_root).validate(
          manifest:,
          manifest_path:,
          module_resolution: resolution,
          module_lock:,
          offline: !offline.nil?
        )
        puts "Terraform/OpenTofu and Helm/Kubernetes validation passed: #{manifest_path}"
        return
      end

      verify_destroy_protection!(manifest, manifest_path)
      puts "Manifest is valid: #{manifest_path}"
      puts "Provider: #{manifest.provider}"
      puts "Family: #{manifest.family}" unless manifest.family.nil?
      puts "Workload kind: #{manifest.workload_kind}" unless manifest.workload_kind.nil?
      puts "Blueprint: #{manifest.composer_blueprint}" unless manifest.composer_blueprint.nil?
      puts "Variant: #{manifest.composer_variant}" unless manifest.composer_variant.nil?
      puts
      puts "Next step:"
      puts "  opsd render manifest #{manifest_path} --output <directory>"
    end

    def run_validate_module
      module_path = @argv.shift
      return puts(validate_usage) if module_path.nil? || help_flag?(module_path) || help_requested?
      raise "Usage: opsd validate module <module.yaml>" unless @argv.empty?

      metadata = KubernetesModule.load(module_path)
      metadata.validate!

      puts "Kubernetes module metadata is valid: #{module_path}"
      puts "Module: #{metadata.data.dig('metadata', 'id')}"
      puts "Layer: #{metadata.data.dig('spec', 'layer')}"
      puts "Ownership: #{metadata.data.dig('spec', 'ownership', 'type')}"
    end

    def run_diff
      return puts(diff_usage) if help_requested?

      require_relative "managed_output"
      directory = @argv.shift
      source = @argv.last if @argv.size == 2 && @argv.first == "--manifest"
      raise diff_usage unless directory && (@argv.empty? || source)

      changes, changed = ManagedOutput.new(directory).compare(source:)
      changes.each { |kind, path| puts "#{kind} #{path.dump}" }
      puts "No changes" if changes.empty?
      exit 1 if changed
    rescue StandardError => e
      warn e.message
      exit 2
    end

    def run_render
      subject = @argv.shift

      case subject
      when nil, "--help", "-h", "help"
        puts render_usage
        return
      when "manifest"
        manifest_path = @argv.shift
      else
        manifest_path = subject
      end

      return puts(render_usage) if manifest_path.nil? || help_flag?(manifest_path) || help_requested?

      output = parse_output_flag
      raise "Missing required flag: --output <directory>" if output.nil?
      include_platform = @argv.delete("--include-platform")
      raise "Usage: opsd render manifest <manifest.yaml> --output <directory>" unless @argv.empty?

      manifest = load_manifest(manifest_path)
      manifest.validate!
      capability_validator.validate!(manifest)
      if include_platform && manifest.family != "kubernetes"
        raise "The --include-platform option is supported for Kubernetes manifests only."
      end

      lock_path = Pathname(lock_path_for_manifest(manifest_path))
      if include_platform && !lock_path.file?
        raise "Kubernetes rendering requires a pinned opsd.lock.yaml; run `opsd modules sync #{Shellwords.escape(manifest_path)}` first."
      end
      if include_platform
        ModulesSynchronizer.new(workspace_root: @workspace, env: ENV, module_catalog: module_catalog).verify(manifest_path:)
      end
      resolution = module_catalog.resolve(manifest.provider, lockfile_path: lock_path)
      generated = module_catalog.lock_data_for(resolution)
      existing = YAML.load_file(lock_path) if lock_path.file?
      module_lock = render_lock(existing, generated)
      workspace_lock = include_platform ? existing : updated_lock(existing, generated, resolution)
      scenario_id = Renderer.new(app_root: @app_root, workspace_root: resolution.fetch(:workspace_root)).render(
        manifest,
        output,
        module_lock:, source_lock: workspace_lock,
        module_source: include_platform ? resolution : resolution.merge(synced: false)
      ) do |stage|
        if include_platform
          PlatformRenderer.new(workspace_root: @workspace).render(manifest:, rendered_dir: stage, module_lock:)
        end
      end
      lock_path.write(YAML.dump(workspace_lock)) unless existing == workspace_lock

      puts "Rendered stack: #{output}"
      puts "Source scenario: #{scenario_id}"
      puts "Module release: #{resolution.fetch(:version)}"
      puts "Module commit: #{resolution.fetch(:commit)}"
      puts "Lock file: #{lock_path}"
      puts
      puts "Next steps:"
      puts "  cd #{output}"
      puts "  tofu init -backend=false -input=false"
      puts "  umask 077"
      puts "  tofu plan -out=review.tfplan && tofu show -json review.tfplan > review.json && opsd verify plan review.json"
      puts "  # Apply only the verified and approved review.tfplan. Keep both plan files private."
      puts "  opsd bootstrap --manifest #{Shellwords.escape(File.expand_path(manifest_path))}  # install Argo CD and configure Git repository access"
    end

    # Rendered artifacts retain the exact provider pin. Only the workspace
    # lock refreshes resolution metadata for synchronized module trees.
    def render_lock(existing, generated)
      return generated unless existing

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

    def run_modules
      action = @argv.shift
      return puts(modules_usage) if action.nil? || help_flag?(action) || help_requested?
      raise "Unsupported modules action: #{action}" unless action == "sync"

      manifest_path = @argv.shift
      return puts(modules_usage) if manifest_path.nil? || help_flag?(manifest_path)
      update = @argv.delete("--update")
      raise "Usage: opsd modules sync <manifest.yaml> [--update]" unless @argv.empty?

      lock = ModulesSynchronizer.new(
        workspace_root: @workspace,
        env: ENV,
        module_catalog: module_catalog
      ).sync(manifest_path:, update: !update.nil?)

      puts "Synchronized OPSd modules into #{@workspace}"
      puts "DigitalOcean modules: #{lock.dig('provider_modules', 'version')} (#{lock.dig('provider_modules', 'commit')})"
      puts "Kubernetes modules: #{lock.dig('kubernetes_modules', 'version')} (#{lock.dig('kubernetes_modules', 'commit')})"
      puts "Pinned Helm charts: #{Array(lock['helm_charts']).length}"
      puts "Lock file: #{Pathname(manifest_path).expand_path.dirname.join('opsd.lock.yaml')}"
    end

    def run_bootstrap
      return puts(bootstrap_usage) if help_requested?

      manifest_path = if @argv.empty?
                        nil
                      elsif @argv.length == 2 && @argv.first == "--manifest" && !@argv.last.to_s.empty?
                        @argv.last
                      else
                        raise "Usage: opsd bootstrap [--manifest <path>]"
                      end

      gitops_repository = nil
      if manifest_path
        manifest = load_manifest(manifest_path)
        manifest.validate!
        gitops_repository = manifest.gitops_repository
      end

      KubernetesBootstrap.new.run(gitops_repository:)
    end

    def run_export
      subject = @argv.shift

      case subject
      when nil, "--help", "-h", "help"
        puts export_usage
        return
      when "exit-pack"
        rendered_path = @argv.shift
        return puts(export_usage) if rendered_path.nil? || help_flag?(rendered_path) || help_requested?
        run_export_exit_pack(rendered_path)
      else
        raise "Unsupported export target: #{subject}"
      end
    end

    def run_export_exit_pack(rendered_path)
      output_path = nil
      until @argv.empty?
        token = @argv.shift
        case token
        when "--output"
          output_path = @argv.shift
          raise "Missing value for --output" if output_path.nil? || output_path.empty?
        else
          raise "Unknown export exit-pack option: #{token}"
        end
      end

      raise "Usage: opsd export exit-pack <rendered-directory> --output <archive.tar.gz>" if output_path.nil?

      metadata = exit_pack_exporter.export(rendered_path, output_path)

      puts "Exported exit pack: #{output_path}"
      puts "Source directory: #{rendered_path}"
      puts "OPSd version: #{metadata.fetch('opsd_version')}"
      puts "Artifacts: #{metadata.fetch('artifacts').map { |artifact| artifact.fetch('path') }.join(', ')}"
    end

    def parse_output_flag
      flag = @argv.shift
      return nil unless flag == "--output"

      @argv.shift
    end

    def load_manifest(path)
      data = YAML.load_file(path)
      provider = data["spec"]["provider"] if data.is_a?(Hash) && data["spec"].is_a?(Hash)
      providers = contract_store.active_provider_names
      profile_catalog = manifest_profile_catalog(provider) if providers.include?(provider)
      Manifest.new(
        data,
        source_path: path,
        profile_catalog: profile_catalog,
        supported_providers: providers
      )
    rescue Errno::ENOENT
      raise "Manifest file not found: #{path}"
    rescue Psych::SyntaxError => e
      raise "YAML syntax error in #{path}: #{e.message}"
    end

    def exit_pack_exporter
      @exit_pack_exporter ||= ExitPackExporter.new
    end

    def display_path(path)
      path = Pathname(path).expand_path
      home = Pathname(ENV.fetch("HOME")).expand_path

      relative = path.relative_path_from(home)
      return "~" if relative.to_s == "."

      File.join("~", relative.to_s)
    rescue ArgumentError
      path.to_s
    end

    def template_store
      @template_store ||= TemplateStore.new(
        app_root: @app_root,
        workspace_root: catalog_workspace_root,
        contract_store: contract_store
      )
    end

    def capability_validator
      @capability_validator ||= capability_validator_for(effective_provider)
    end

    def capability_validator_for(provider)
      ManifestCapabilitiesValidator.new(template_store: template_store, provider: provider)
    end

    def config_store
      @config_store ||= ConfigStore.new(
        workspace_root: @workspace,
        supported_providers: contract_store.active_provider_names
      )
    end

    def module_catalog
      @module_catalog ||= ModuleCatalog.new(
        workspace_root: @workspace,
        contract_store: contract_store
      )
    end

    def provider_catalog_store
      @provider_catalog_store ||= ProviderCatalogStore.new(workspace_root: catalog_workspace_root)
    end

    def contract_store
      @contract_store ||= ContractStore.new(app_root: @app_root)
    end

    def manifest_profile_catalog(provider)
      workspace_store = ProviderCatalogStore.new(workspace_root: @workspace)
      workspace_store.profile_catalog(provider)
    rescue RuntimeError => e
      raise unless e.message.start_with?("Provider metadata not found for #{provider}:")

      provider_catalog_store.profile_catalog(provider)
    end

    def effective_provider
      selected_profile_provider || raise("No profile selected. Use `opsd config profile use <profile>` or set OPSD_PROFILE to a profile with a provider configured.")
    end

    def catalog_workspace_root
      @catalog_workspace_root ||= catalog_resolution.fetch(:workspace_root)
    end

    def catalog_resolution
      @catalog_resolution ||= module_catalog.resolve(effective_provider)
    end

    def verify_destroy_protection!(manifest, manifest_path)
      protection = DestroyProtection.new(manifest)
      return if protection.requests.empty?

      resolution = module_catalog.resolve(manifest.provider, lockfile_path: lock_path_for_manifest(manifest_path))
      protection.verify!(resolution.fetch(:workspace_root), source: resolution)
    end

    def lock_path_for_manifest(manifest_path)
      Pathname(manifest_path).expand_path.dirname.join("opsd.lock.yaml")
    end

    def ensure_provider_supported_for_catalog!
      provider = effective_provider
      return if template_store.provider_supported?(provider) && !template_store.blueprint_entries(provider: provider).empty?

      available = template_store.providers
      if available.empty?
        raise "Provider #{provider} is not supported yet."
      end

      if available.length == 1
        raise "Provider #{provider} is not supported yet. Currently supported provider: #{available.first}."
      end

      raise "Provider #{provider} is not supported yet. Currently supported providers: #{available.join(', ')}."
    end

    # The website extracts these usage methods directly from cli.rb in the docs snapshot.
    def usage
      help_block(
        "Usage: opsd <command>",
        [
          [
            "Basics",
            [
              ["help", "Show help for commands"],
              ["version", "Print the CLI version"],
              ["completion", "Generate shell completion scripts or install a loader"],
              ["config", "Manage OPSd CLI context such as active provider"],
            ]
          ],
          [
            "Discovery",
            [
              ["list", "Browse blueprint catalog data discovered from workspace modules"],
              ["describe", "Show details for a specific blueprint"]
            ]
          ],
          [
            "Workflow",
            [
              ["init", "Create starter manifests from blueprints"],
              ["validate", "Validate a manifest or Kubernetes module metadata"],
              ["verify", "Verify config or plan against the OPSd contract"],
              ["diff", "Compare local files with the last managed render"],
              ["render", "Render a manifest into a runnable OpenTofu stack"],
              ["bootstrap", "Wait for a Kubernetes cluster and install Argo CD"],
              ["export", "Package a rendered handoff into a portable exit pack"]
            ]
          ],
          [
            "Mutations",
            [
              ["add", "Add supported resources to an existing manifest"],
              ["resize", "Resize supported resources in an existing manifest"],
              ["scale", "Scale supported replicated resources"],
              ["attach", "Attach supported resources to each other"],
              ["detach", "Detach supported resources from each other"],
              ["remove", "Remove supported resources from an existing manifest"]
            ]
          ]
        ]
      )
    end

    def completion_usage
      help_block(
        "Usage: opsd completion <bash|zsh|fish>",
        [
          [
            "Commands",
            [
              ["install", "Install a completion loader or snapshot"]
            ]
          ],
          [
            "Shells",
            [
              ["bash", "Generate Bash completion"],
              ["zsh", "Generate Zsh completion"],
              ["fish", "Generate Fish completion"]
            ]
          ]
        ]
      )
    end

    def list_usage
      help_block(
        "Usage: opsd list blueprints",
        [
          [
            "Commands",
            [
              ["blueprints", "Browse blueprint catalog data discovered from workspace modules"]
            ]
          ]
        ]
      )
    end

    def describe_usage
      help_block(
        "Usage: opsd describe blueprint <blueprint> [--variant <variant>]",
        [
          [
            "Options",
            [
              ["--variant <variant>", "Select a blueprint variant"]
            ]
          ]
        ]
      )
    end

    def config_usage
      help_block(
        "Usage: opsd config <command>",
        [
          [
            "Commands",
            [
              ["profile", "Manage named profiles and profile configuration"]
            ]
          ]
        ]
      )
    end

    def config_profile_usage
      help_block(
        "Usage: opsd config profile <command>",
        [
          [
            "Commands",
            [
              ["list", "List configured profiles"],
              ["show", "Show profile details and status"],
              ["create", "Create a new profile"],
              ["edit", "Edit an existing profile"],
              ["use", "Select the current profile"],
              ["current", "Show the current profile"]
            ]
          ]
        ]
      )
    end

    def config_profile_use_usage
      help_block(
        "Usage: opsd config profile use <profile>",
        [
          [
            "Profiles",
            config_store.profile_names.map do |profile|
              [profile, "Select this profile as current"]
            end
          ]
        ]
      )
    end

    def config_profile_current_usage
      help_block("Usage: opsd config profile current")
    end

    def init_usage
      help_block(
        "Usage: opsd init blueprint <blueprint> [output.yaml] [--variant <variant>] [--wizard]",
        [
          [
            "Options",
            [
              ["--variant <variant>", "Choose the blueprint variant to seed"],
              ["--wizard", "Guide the user through the manifest inputs interactively"]
            ]
          ]
        ]
      )
    end

    def validate_usage
      help_block(
        "Usage: opsd validate manifest <manifest.yaml> [--platform [--offline]] | module <module.yaml>",
        [
          [
            "Before render",
            [
              ["check", "Check a manifest or Kubernetes module metadata before use"],
              ["--platform", "Validate generated Terraform/OpenTofu and pinned Helm/Kubernetes artifacts"],
              ["--offline", "Use only cached provider plugins and Kubernetes schemas; fail if a cache entry is missing"]
            ]
          ]
        ]
      )
    end

    def verify_usage
      help_block(
        "Usage: opsd verify <config|plan|lifecycle> <file>",
        [
          [
            "Commands",
            [
              ["config", "Verify a manifest against the OPSd contract"],
              ["plan", "Verify an OpenTofu plan against the OPSd contract"],
              ["lifecycle", "Verify a version set against lifecycle compatibility data"]
            ]
          ]
        ]
      )
    end

    def diff_usage
      "Usage: opsd diff <directory> [--manifest <manifest.yaml>]"
    end

    def render_usage
      help_block(
        "Usage: opsd render manifest <manifest.yaml> --output <directory> [--include-platform]",
        [
          [
            "Options",
            [
              ["--output <directory>", "Write the runnable OpenTofu stack to this directory"],
              ["--include-platform", "Render enabled Helm charts from the locked local artifacts"]
            ]
          ]
        ]
      )
    end

    def modules_usage
      help_block(
        "Usage: opsd modules sync <manifest.yaml> [--update]",
        [
          [
            "Commands",
            [
              ["sync", "Materialize the pinned DigitalOcean and Kubernetes modules and cache their Helm charts"]
            ]
          ],
          [
            "Options",
            [
              ["--update", "Resolve current refs and explicitly update the module and chart pins"]
            ]
          ]
        ]
      )
    end

    def bootstrap_usage
      help_block(
        "Usage: opsd bootstrap [--manifest <path>]",
        [
          [
            "Description",
            [
              ["Behavior", "Wait for nodes in the active kubectl context to become Ready, install Argo CD, and optionally configure the manifest GitOps repository."],
              ["Requirements", "Requires kubectl, Helm and Git to be available in PATH."],
              ["Repository credentials", "For HTTPS use OPSD_ARGOCD_REPO_USERNAME and OPSD_ARGOCD_REPO_PASSWORD; for SSH use OPSD_ARGOCD_REPO_SSH_PRIVATE_KEY. Secrets are sent directly to Kubernetes and are never written to generated files."],
              ["Module source", "Reads the Argo CD module from modules-kubernetes at main by default; override with OPSD_MODULES_KUBERNETES_REF."],
              ["Repeat runs", "Safe to rerun on a bootstrapped cluster."]
            ]
          ]
        ]
      )
    end

    def export_usage
      help_block(
        "Usage: opsd export exit-pack <rendered-directory> --output <archive.tar.gz>",
        [
          [
            "Commands",
            [
              ["exit-pack", "Bundle the rendered stack, manifest, lock file, and handoff notes"]
            ]
          ],
          [
            "Options",
            [
              ["--output <archive.tar.gz>", "Write the exit pack archive to this file"]
            ]
          ]
        ]
      )
    end

    def add_usage
      help_block(
        "Usage: opsd add <resource> <manifest.yaml> [options...]",
        [
          [
            "Resources",
            [
              ["compute-group", "Add a compute group to a manifest"],
              ["database", "Add a database to a manifest"],
              ["cache", "Add a cache to a manifest"],
              ["object-storage", "Add object storage to a manifest"],
              ["cdn-endpoint", "Add a CDN endpoint to a manifest"],
              ["load-balancer", "Add a load balancer to a manifest"],
              ["node", "Add a node to a manifest"]
            ]
          ]
        ]
      )
    end

    def resize_usage
      help_block(
        "Usage: opsd resize <resource> <manifest.yaml> <resource-id> --profile <profile>",
        [
          [
            "Resources",
            [
              ["compute-group", "Resize a compute group"],
              ["cache", "Resize a cache"],
              ["database", "Resize a database"]
            ]
          ]
        ]
      )
    end

    def scale_usage
      help_block(
        "Usage: opsd scale compute-group <manifest.yaml> <compute-group-id> --replicas <count>",
        [
          [
            "Options",
            [
              ["--replicas <count>", "Desired replica count"]
            ]
          ]
        ]
      )
    end

    def attach_usage
      help_block(
        "Usage: opsd attach compute-group <manifest.yaml> <compute-group-id> --to <load-balancer-id>",
        [
          [
            "Options",
            [
              ["--to <load-balancer-id>", "Attach to a load balancer"]
            ]
          ]
        ]
      )
    end

    def detach_usage
      help_block(
        "Usage: opsd detach compute-group <manifest.yaml> <compute-group-id> --from <load-balancer-id>",
        [
          [
            "Options",
            [
              ["--from <load-balancer-id>", "Detach from a load balancer"]
            ]
          ]
        ]
      )
    end

    def remove_usage
      help_block(
        "Usage: opsd remove <resource> <manifest.yaml> <resource-id>",
        [
          [
            "Resources",
            [
              ["compute-group", "Remove a compute group from a manifest"],
              ["database", "Remove a database from a manifest"],
              ["cache", "Remove a cache from a manifest"],
              ["object-storage", "Remove object storage from a manifest"],
              ["load-balancer", "Remove a load balancer from a manifest"],
              ["cdn-endpoint", "Remove a CDN endpoint from a manifest"],
              ["node", "Remove a node from a manifest"]
            ]
          ]
        ]
      )
    end

    def help_block(usage_line, groups = [])
      lines = [usage_line]

      groups.each do |heading, rows|
        lines << ""
        lines << "#{heading}:"
        lines << help_table(rows)
      end

      lines.join("\n")
    end

    def help_flag?(value)
      value == "--help" || value == "-h"
    end

    def help_requested?(*values)
      Array(values).flatten.compact.any? { |value| help_flag?(value) } || @argv.any? { |value| help_flag?(value) }
    end

    def help_table(rows)
      width = rows.map { |label, _description| label.length }.max || 0
      rows.map { |label, description| format("  %-#{width}s  %s", label, description) }.join("\n")
    end

    def completion_install_usage
      help_block(
        "Usage: opsd completion install [--snapshot] <bash|zsh|fish>",
        [
          [
            "Options",
            [
              ["--snapshot", "Write a one-time completion snapshot"]
            ]
          ],
          [
            "Shells",
            [
              ["bash", "Install Bash completion"],
              ["zsh", "Install Zsh completion"],
              ["fish", "Install Fish completion"]
            ]
          ]
        ]
      )
    end

    def version_usage
      <<~TEXT
        Usage: opsd version

        Print the CLI version.
      TEXT
    end
  end
end
