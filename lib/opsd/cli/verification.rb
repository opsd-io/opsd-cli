# frozen_string_literal: true

module OPSd
  class CLI
    module Verification
      private

      def run_verify
        subject = @argv.shift

        case subject
        when nil, "--help", "-h", "help"
          puts verify_usage
          return
        when "config"
          manifest_path = @argv.shift
          return run_verify_config(manifest_path)
        when "plan"
          plan_path = @argv.shift
          return run_verify_plan(plan_path)
        when "lifecycle"
          lifecycle_path = @argv.shift
          return run_verify_lifecycle(lifecycle_path)
        else
          raise "Unsupported verify target: #{subject}"
        end
      end

      def config_verifier
        @config_verifier ||= ConfigVerifier.new(
          contract_store: contract_store,
          template_store: template_store
        )
      end

      def plan_verifier
        @plan_verifier ||= PlanVerifier.new(contract_store: contract_store)
      end

      def print_verification_findings(findings, show_address: false)
        { "blocking" => "Blocking findings", "warning" => "Warnings" }.each do |severity, heading|
          group = findings.select { |finding| finding.severity == severity }
          next if group.empty?

          puts "#{heading}:"
          group.each do |finding|
            address = finding.address if show_address
            suffix = address.to_s.empty? ? "" : " (#{address})"
            puts "  - [#{finding.code}] #{finding.message}#{suffix}"
          end
        end
      end

      def print_verification_success(manifest_path, manifest, findings)
        puts "Config is valid: #{manifest_path}"
        puts "Provider: #{manifest.provider}"
        puts "Family: #{manifest.family}" unless manifest.family.nil?
        puts "Blueprint: #{manifest.composer_blueprint}" unless manifest.composer_blueprint.nil?
        puts "Variant: #{manifest.composer_variant}" unless manifest.composer_variant.nil?
        print_verification_findings(findings)
        puts
        puts "Next step:"
        puts "  opsd render manifest #{manifest_path} --output <directory>"
      end

      def print_plan_verification_success(plan_path, plan, findings)
        summary = plan_verifier.change_summary(plan)
        puts "Plan is supported: #{plan_path}"
        puts "Additive changes: #{summary.fetch("additive")}"
        puts "Updates: #{summary.fetch("updates")}"
        puts "Destructive changes: #{summary.fetch("destructive")}"
        puts "Replacements: #{summary.fetch("replacements")}"
        puts "No-op changes: #{summary.fetch("noop")}"
        puts "Unknown changes: #{summary.fetch("unknown")}"
        print_verification_findings(findings, show_address: true)
      end

      def print_lifecycle_verification_success(lifecycle_path, snapshot, findings)
        summary = lifecycle_verifier.summary(snapshot)

        puts "Lifecycle is compatible: #{lifecycle_path}"
        summary.each do |component|
          puts "#{component['label']}: #{format_lifecycle_component_summary(component)}"
        end
        print_verification_findings(findings)
      end

      def run_verify_config(manifest_path)
        return puts(verify_usage) if manifest_path.nil? || help_flag?(manifest_path) || help_requested?
        raise "Usage: opsd verify config <manifest.yaml>" unless @argv.empty?

        manifest = load_manifest(manifest_path)
        findings = config_verifier.verify(manifest)

        if findings.any?(&:blocking?)
          raise OPSd::ConfigVerifier::VerificationError.new(findings, manifest_path: manifest_path)
        end

        manifest_operations.verify_destroy_protection!(manifest, manifest_path)
        print_verification_success(manifest_path, manifest, findings)
      end

      def run_verify_plan(plan_path)
        return puts(verify_usage) if plan_path.nil? || help_flag?(plan_path) || help_requested?
        raise "Usage: opsd verify plan <plan-json>" unless @argv.empty?

        plan = load_json_file(plan_path, label: "Plan")
        findings = plan_verifier.verify(plan)

        if findings.any?(&:blocking?)
          raise OPSd::PlanVerifier::VerificationError.new(findings, plan_path: plan_path)
        end

        print_plan_verification_success(plan_path, plan, findings)
      end

      def run_verify_lifecycle(lifecycle_path)
        return puts(verify_usage) if lifecycle_path.nil? || help_flag?(lifecycle_path) || help_requested?
        raise "Usage: opsd verify lifecycle <snapshot-json>" unless @argv.empty?

        snapshot = load_json_file(lifecycle_path)
        findings = lifecycle_verifier.verify(snapshot)

        if findings.any?(&:blocking?)
          raise OPSd::LifecycleVerifier::VerificationError.new(findings, lifecycle_path: lifecycle_path)
        end

        print_lifecycle_verification_success(lifecycle_path, snapshot, findings)
      end

      def lifecycle_verifier
        @lifecycle_verifier ||= LifecycleVerifier.new(contract_store: contract_store)
      end

      def format_lifecycle_component_summary(component)
        status = component.fetch("status", "unknown")
        version = component["version"]
        upgrade_path = component["upgrade_path"]

        case status
        when "supported"
          "supported (#{version})"
        when "deprecated"
          format_lifecycle_version_status("deprecated", version, upgrade_path)
        when "unsupported-with-upgrade"
          format_lifecycle_version_status("unsupported", version, upgrade_path)
        when "unsupported"
          format_lifecycle_version_status("unsupported", version, nil)
        when "missing"
          "missing"
        when "unavailable"
          "compatibility data unavailable"
        else
          status.to_s
        end
      end

      def format_lifecycle_version_status(label, version, upgrade_path)
        text = "#{label} (#{version})"
        text += " -> #{upgrade_path}" if upgrade_path && !upgrade_path.to_s.empty?
        text
      end

      def load_json_file(path, label: "JSON")
        JSON.parse(File.read(path))
      rescue Errno::ENOENT
        raise "#{label} file not found: #{path}"
      rescue JSON::ParserError => e
        raise "JSON syntax error in #{path}: #{e.message}"
      end
    end
  end
end
