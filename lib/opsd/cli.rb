# frozen_string_literal: true

require "pathname"
require "json"
require "shellwords"
require "open3"
require "yaml"
require "fileutils"

require_relative "manifest"
require_relative "commands"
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
  autoload :ManifestOperations, File.expand_path("manifest_operations", __dir__)
  autoload :ModuleCatalog, File.expand_path("module_catalog", __dir__)
  autoload :ModulesSynchronizer, File.expand_path("modules_synchronizer", __dir__)
  autoload :PlatformRenderer, File.expand_path("platform_renderer", __dir__)
  autoload :PlatformValidator, File.expand_path("platform_validator", __dir__)
  autoload :Renderer, File.expand_path("renderer", __dir__)
  autoload :ShellCompletion, File.expand_path("shell_completion", __dir__)

  class CLI
    COMMAND_HANDLERS = {
      nil => :show_usage,
      "--help" => :show_usage,
      "-h" => :show_usage,
      "help" => :run_help,
      "version" => :run_version,
      "completion" => :run_completion,
      "config" => :run_config,
      "list" => :run_list,
      "describe" => :run_describe,
      "init" => :run_init,
      "validate" => :run_validate,
      "verify" => :run_verify,
      "diff" => :run_diff,
      "render" => :run_render,
      "modules" => :run_modules,
      "bootstrap" => :run_bootstrap,
      "export" => :run_export
    }.freeze

    HELP_USAGE_METHODS = {
      "version" => :version_usage,
      "list" => :list_usage,
      "blueprints" => :list_usage,
      "describe" => :describe_usage,
      "init" => :init_usage,
      "validate" => :validate_usage,
      "verify" => :verify_usage,
      "diff" => :diff_usage,
      "render" => :render_usage,
      "modules" => :modules_usage,
      "bootstrap" => :bootstrap_usage,
      "export" => :export_usage,
      "resize" => :resize_usage,
      "scale" => :scale_usage,
      "attach" => :attach_usage,
      "detach" => :detach_usage,
      "remove" => :remove_usage
    }.freeze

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
      if (path = Commands::ALIASES[command])
        command = path.first
        @argv.unshift(*path.drop(1))
      end

      dispatch_command(command)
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

    def dispatch_command(command)
      handler = COMMAND_HANDLERS[command]
      return send(handler) if handler
      return run_mutation(command) if Mutations::TARGETS.key?(command)

      show_usage
      exit(1)
    end

    def show_usage
      puts usage
    end

    def run_version
      puts OPSd::VERSION
    end

    def run_help
      topic = @argv.shift
      return puts(send(HELP_USAGE_METHODS.fetch(topic))) if HELP_USAGE_METHODS.key?(topic)
      return run_completion_help if topic == "completion"
      return run_config_help if topic == "config"
      return puts(add_usage(@argv.first)) if topic == "add"

      show_usage
    end

    def run_completion_help
      if @argv.first == "install"
        @argv.shift
        puts completion_install_usage
      else
        puts completion_usage
      end
    end

    def run_config_help
      return puts(config_usage) unless @argv.first == "profile"

      @argv.shift
      return run_config_profile_action_help if %w[use current].include?(@argv.first)

      puts config_profile_usage
    end

    def run_config_profile_action_help
      action = @argv.shift
      puts(action == "use" ? config_profile_use_usage : config_profile_current_usage)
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

      return puts(validate_usage) if help_requested?(manifest_path)
      raise validate_usage if missing_path?(manifest_path)

      platform = !!@argv.delete("--platform")
      offline = !!@argv.delete("--offline")
      raise "Usage: opsd validate manifest <manifest.yaml> [--platform [--offline]]" unless @argv.empty?

      manifest = manifest_operations.validate(manifest_path:, platform:, offline:)
      if platform
        puts "Terraform/OpenTofu and Helm/Kubernetes validation passed: #{manifest_path}"
        return
      end

      puts "Manifest is valid: #{manifest_path}"
      puts "Provider: #{manifest.provider}"
      puts "Family: #{manifest.family}" unless manifest.family.nil?
      puts "Workload kind: #{manifest.workload_kind}" unless manifest.workload_kind.nil?
      puts "Blueprint: #{manifest.composer_blueprint}" unless manifest.composer_blueprint.nil?
      puts "Variant: #{manifest.composer_variant}" unless manifest.composer_variant.nil?
      puts
      puts "Next step:"
      print_render_step(manifest_path, manifest)
    end

    def print_render_step(path, manifest)
      apps = manifest.kubernetes_component_enabled?(layer: "applications", component: "web-app")
      puts "  opsd modules sync #{path}" if apps
      puts "  opsd render manifest #{path} --output <directory>#{' --include-platform' if apps}"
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

      changes, changed = ManagedOutput.new(directory).compare(source:, workspace_root: @workspace)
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

      return puts(render_usage) if help_requested?(manifest_path)
      raise render_usage if missing_path?(manifest_path)

      output = parse_output_flag
      include_platform = @argv.delete("--include-platform")
      raise "Usage: opsd render manifest <manifest.yaml> --output <directory>" unless @argv.empty?

      result = manifest_operations.render(manifest_path:, output_dir: output, include_platform: !!include_platform)
      scenario_id = result.scenario_id
      resolution = result.resolution
      lock_path = result.lock_path

      puts "Rendered stack: #{output}"
      puts "Source scenario: #{scenario_id}"
      puts "Module release: #{resolution.fetch(:version)}"
      puts "Module commit: #{resolution.fetch(:commit)}"
      puts "Lock file: #{lock_path}"
      rendered = Pathname(output)
      puts "Local preview complete. No cloud resources were provisioned."
      puts "Review #{rendered.join('main.tf')} and #{rendered.join('opsd.auto.tfvars')}."
      workloads = rendered.join("layers/40-applications/workloads.yaml")
      puts "Review #{workloads} and its README for required objects." if workloads.file?
      puts "Check the rendered module versions in #{rendered.join('opsd.lock.yaml')}. You can stop here."
      puts
      puts "Deployment is separate. The first apply can create billable resources."
      if resolution[:provider] == "digitalocean"
        puts "For local and CI examples using TF_VAR_digitalocean_token, see #{rendered.join('README.md')}."
      end
      puts "Use durable state and credentials, review costs and confirm the target cluster before installing Argo CD."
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
      ).sync(manifest_path:, update: !update.nil?) { |message| warn message if $stderr.tty? }

      puts "Synchronized OPSd modules into #{@workspace}"
      puts "DigitalOcean modules: #{lock.dig('provider_modules', 'version')} (#{lock.dig('provider_modules', 'commit')})"
      puts "Kubernetes modules: #{lock.dig('kubernetes_modules', 'version')} (#{lock.dig('kubernetes_modules', 'commit')})"
      puts "Pinned Helm charts: #{Array(lock['helm_charts']).length}"
      puts "Lock file: #{ModuleLock.path_for(manifest_path, workspace_root: @workspace)}"
    end

    def run_bootstrap
      return puts(bootstrap_usage) if help_requested?

      options = {}
      @argv.each_slice(2) do |flag, value|
        unless Commands.flags("bootstrap").include?(flag) && !options.key?(flag) &&
               !value.to_s.strip.empty? && !value.start_with?("-")
          raise bootstrap_usage.lines.first.chomp
        end
        options[flag] = value
      end
      manifest_path = options["--manifest"]
      gitops_repository = nil
      if manifest_path
        manifest = load_manifest(manifest_path)
        manifest.validate!
        gitops_repository = manifest.gitops_repository
      end

      KubernetesBootstrap.new.run(gitops_repository:, manifest:, context: options["--context"])
    end

    def run_export
      subject = @argv.shift

      case subject
      when nil, "--help", "-h", "help"
        puts export_usage
        return
      when "exit-pack"
        rendered_path = @argv.shift
        return puts(export_usage) if help_requested?(rendered_path)
        raise export_usage if missing_path?(rendered_path)

        run_export_exit_pack(rendered_path)
      else
        raise "Unsupported export target: #{subject}"
      end
    end

    def run_export_exit_pack(rendered_path)
      output_path = parse_output_flag
      raise export_usage unless @argv.empty?

      metadata = exit_pack_exporter.export(rendered_path, output_path)

      puts "Exported exit pack: #{output_path}"
      puts "Source directory: #{rendered_path}"
      puts "OPSd version: #{metadata.fetch('opsd_version')}"
      puts "Artifacts: #{metadata.fetch('artifacts').map { |artifact| artifact.fetch('path') }.join(', ')}"
    end

    def parse_output_flag
      raise "Missing required flag: --output <path>" unless @argv.shift == "--output"

      path = @argv.shift
      raise "Missing value for --output" if missing_path?(path)

      path
    end

    def missing_path?(path)
      path.to_s.strip.empty? || path.start_with?("-")
    end

    def manifest_operations
      @manifest_operations ||= ManifestOperations.new(
        app_root: @app_root, workspace_root: @workspace, provider: selected_profile_provider,
        contract_store:, module_catalog:, output: $stdout
      )
    end

    def load_manifest(path)
      manifest_operations.load_manifest(path)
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

    def effective_provider
      selected_profile_provider || raise("No profile selected. Use `opsd config profile use <profile>` or set OPSD_PROFILE to a profile with a provider configured.")
    end

    def catalog_workspace_root
      @catalog_workspace_root ||= catalog_resolution.fetch(:workspace_root)
    end

    def catalog_resolution
      @catalog_resolution ||= module_catalog.resolve(effective_provider)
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
        Commands::HELP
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
              ["remove-token", "Remove a legacy token from the local profile"],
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
        "Usage: opsd init blueprint <blueprint> [output.yaml] [--variant <variant>] [--wizard]\n" \
        "       opsd init application <pattern> <new-directory> [--managed-database]",
        [
          [
            "Application patterns (local previews)",
            [
              ["internal", "Private HTTP service"],
              ["public", "HTTPS gateway and an internal API"],
              ["managed-database", "API with managed PostgreSQL"],
              ["stateful", "App files and MySQL on separate development volumes"],
              ["stateful <new-directory> --managed-database", "Keep app files and use managed MySQL instead"]
            ]
          ],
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
      help_block("Usage: opsd validate manifest <manifest.yaml> [--platform [--offline]] | module <module.yaml>",
                 [["Options", Commands.option_help("validate manifest")]])
    end

    def verify_usage
      help_block(
        "Usage: opsd verify <config|plan|lifecycle> <file>",
        [
          [
            "Examples",
            [
              ["opsd verify config demo.yaml", "Check manifest YAML for policy findings after validation"],
              ["opsd verify plan review.json", "Review counts and blocking changes in JSON from tofu show -json"],
              ["opsd verify lifecycle snapshot.json", "Check exact versions in a JSON snapshot against the lifecycle contract"]
            ]
          ],
          [
            "Results",
            [
              ["Exit 0", "Review any warnings before continuing"],
              ["Exit 1", "Resolve blocking findings or input errors before continuing"]
            ]
          ],
          [
            "Lifecycle snapshot",
            [
              ["provider", "Use provider_modules.provider from opsd.lock.yaml (for example digitalocean)"],
              ["provider_version", "Copy the module tag from opsd.lock.yaml, including the leading v (for example v0.3.0)"],
              ["tofu_version", "Use terraform_version from tofu version -json (for example 1.12.6)"],
              ["policy_version", "Use the managed policy data version (for example 2). Deprecated versions produce a warning."]
            ]
          ]
        ]
      )
    end

    def diff_usage
      help_block(
        "Usage: opsd diff <directory> [--manifest <manifest.yaml>]",
        [
          [
            "Local review before tofu init",
            [
              ["opsd diff live", "Compare files with .opsd-managed.json without querying the cloud"],
              ["opsd diff live --manifest demo.yaml", "Also compare the source manifest and its effective opsd.lock.yaml"]
            ]
          ],
          [
            "Exit codes",
            [
              ["0", "No failing differences. Extra paths are informational outside strict mode."],
              ["1", "Changed or missing files, changed inputs, or extra paths in strict mode (including .terraform/ and .terraform.lock.hcl)"],
              ["2", "Cannot compare. Check arguments and the managed output baseline."]
            ]
          ]
        ]
      )
    end

    def render_usage
      help_block("Usage: opsd render manifest <manifest.yaml> --output <directory> [--include-platform]",
                 [["Options", Commands.option_help("render manifest")]])
    end

    def modules_usage
      help_block("Usage: opsd modules sync <manifest.yaml> [--update]",
                 [["Options", Commands.option_help("modules sync")]])
    end

    def bootstrap_usage
      help_block(
        "Usage: opsd bootstrap [--context <name>] [--manifest <path>]",
        [
          [
            "Description",
            [
              ["Target", "Pass --context with the exact active kubectl context name. Required for automation. In a terminal, omit it to confirm by typing the name."],
              ["Behavior", "Wait for Ready nodes in the confirmed context, install or update Argo CD, and optionally configure GitOps repository access from --manifest."],
              ["Requirements", "Requires kubectl, Helm and Git to be available in PATH."],
              ["Repository credentials", "For HTTPS use OPSD_ARGOCD_REPO_USERNAME and OPSD_ARGOCD_REPO_PASSWORD; for SSH use OPSD_ARGOCD_REPO_SSH_PRIVATE_KEY. Secrets are sent directly to Kubernetes and are never written to generated files."],
              ["Module source", "Reads the Argo CD module from modules-kubernetes at main by default; override with OPSD_MODULES_KUBERNETES_REF."],
              ["Repeat runs", "Confirm the target on every run. Bootstrap can update the chart and repository Secret."]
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
            "Example",
            [
              ["opsd export exit-pack live --output handoff.tar.gz", "Print the archive path and included artifacts"]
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

    def add_usage(target = nil)
      return add_target_usage(target) if Mutations::TARGETS.fetch("add").include?(target)

      help_block(
        "Usage: opsd add <resource> [<type>] <manifest.yaml> [options...]",
        [
          [
            "Resources",
            [
              ["compute-group", "Add a compute group to a manifest"],
              ["database <engine>", "Specify the database engine before the manifest (postgres or mysql)"],
              ["cache <engine>", "Specify the cache engine before the manifest (valkey)"],
              ["object-storage", "Add object storage to a manifest"],
              ["cdn-endpoint", "Add a CDN endpoint to a manifest"],
              ["load-balancer", "Add a load balancer to a manifest"],
              ["node <type>", "Specify the node type before the manifest (vm)"]
            ]
          ],
          [
            "Examples",
            [
              ["opsd add database postgres demo.yaml --id primary-db", "Check spec.databases, then render and look for the postgres module in main.tf"],
              ["opsd add cache valkey demo.yaml --id primary-cache", "Add Valkey to a supported variant"],
              ["opsd add object-storage demo.yaml --id assets-main", "Requires a variant that renders object storage"]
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
