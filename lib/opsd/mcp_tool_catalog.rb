# frozen_string_literal: true

require "pathname"

require_relative "commands"
require_relative "contract_store"
require_relative "template_store"

module OPSd
  class McpToolCatalog
    Tool = Struct.new(:name, :description, :arguments, :cli, :requires_confirmation, keyword_init: true) do
      def effect
        return "dependency-sync" if name == "modules-sync"
        return "manifest-mutation" if requires_confirmation
        return "generated-files" if %w[validate-manifest render-manifest export-exit-pack].include?(name)

        "read-only"
      end
    end

    CONFIRMATION_DESCRIPTION = "Set true only after the host obtains explicit user approval for this tool " \
                               "and its exact arguments. A model-generated value alone is not consent."

    def initialize(app_root:, workspace_root:, contract_store: nil, template_store: nil)
      @app_root = Pathname(app_root).expand_path
      @workspace_root = Pathname(workspace_root).expand_path
      @contract_store = contract_store || ContractStore.new(app_root: @app_root)
      @template_store = template_store || TemplateStore.new(
        app_root: @app_root,
        workspace_root: @workspace_root,
        contract_store: @contract_store
      )
    end

    def tools
      tool_definitions.map { |entry| tool_payload(entry) }
    end

    def tool(name)
      tool_definitions.find { |entry| entry.name == name.to_s }
    end

    def list
      tools
    end

    def dispatch(name, parameters = {}, confirmed: false)
      entry = tool(name)
      raise "Unsupported MCP tool: #{name}" if entry.nil?

      if entry.requires_confirmation && confirmed != true
        raise "Tool #{name} requires explicit confirmation"
      end

      Commands.argv(entry.cli.join(" "), parameters)
    end

    private

    # Explicit allowlist. New CLI commands are private to the CLI by default.
    TOOLS = {
      "list-blueprints" => ["list blueprints", false, "List the supported OPSd blueprint catalog for the active provider."],
      "describe-blueprint" => ["describe blueprint", false, "Show the selected OPSd blueprint and variant details."],
      "validate-manifest" => ["validate manifest", false, "Validate a manifest; platform validation runs Terraform, OpenTofu, Helm, and kubeconform. Online platform validation can populate caches; offline requires prepared caches."],
      "verify-config" => ["verify config", false, "Verify a manifest against OPSd contract, supported-path, capability, and policy rules."],
      "verify-plan" => ["verify plan", false, "Verify an OpenTofu plan for reversibility and exit-first safety."],
      "verify-lifecycle" => ["verify lifecycle", false, "Verify lifecycle compatibility data against the OPSd lifecycle contract."],
      "render-manifest" => ["render manifest", false, "Render a validated manifest into a runnable OpenTofu stack. Writes generated files and the CLI lock file."],
      "export-exit-pack" => ["export exit-pack", false, "Bundle rendered OPSd output into a portable exit pack. Writes an archive at output_path."],
      "modules-sync" => ["modules sync", true, "Explicitly synchronize provider and Kubernetes modules and Helm archives. Writes managed module trees, caches, and opsd.lock.yaml; may download dependencies. Preserves existing pins unless update=true is explicitly requested."],
      "add-compute-group" => ["add compute-group", true, "Add a compute group to a manifest."],
      "resize-compute-group" => ["resize compute-group", true, "Resize a compute group in a manifest."],
      "scale-compute-group" => ["scale compute-group", true, "Scale a compute group in a manifest."],
      "attach-compute-group" => ["attach compute-group", true, "Attach a compute group to a load balancer."],
      "detach-compute-group" => ["detach compute-group", true, "Detach a compute group from a load balancer."],
      "remove-resource" => ["remove", true, "Remove a resource from a manifest."]
    }.freeze

    def tool_definitions
      TOOLS.map do |name, (path, confirmation, description)|
        arguments = Commands::DEFINITIONS.fetch(path).map { |_, argument| argument.dup }
        Tool.new(name:, description:, arguments:, cli: path.split, requires_confirmation: confirmation)
      end.each do |entry|
        next unless entry.requires_confirmation

        entry.arguments << { "name" => "confirmed", "required" => false, "description" => CONFIRMATION_DESCRIPTION }
        entry.description += " Modifies the manifest file only; does not apply infrastructure." if entry.effect == "manifest-mutation"
        entry.description += " Requires explicit user confirmation through the host."
      end
    end

    private

    def tool_payload(entry)
      {
        "name" => entry.name,
        "description" => entry.description,
        "arguments" => entry.arguments,
        "requires_confirmation" => entry.requires_confirmation,
        "effect" => entry.effect,
        "cli" => entry.cli
      }
    end
  end
end
