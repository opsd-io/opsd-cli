# frozen_string_literal: true

module OPSd
  class CLI
    module Profiles
      private

      def run_config
        subcommand = @argv.shift

        case subcommand
        when nil, "--help", "-h"
          puts config_usage
        when "help"
          puts config_usage
        when "profile"
          run_config_profile
        else
          raise "Unsupported config command: #{subcommand}"
        end
      end

      def run_config_profile
        subcommand = @argv.shift

        case subcommand
        when nil, "--help", "-h", "help"
          puts config_profile_usage
          puts profile_creation_hint
          puts profile_edit_hint
        when "list"
          run_config_profile_list
        when "show"
          run_config_profile_show
        when "create"
          run_config_profile_create
        when "edit"
          run_config_profile_edit
        when "remove-token"
          run_config_profile_remove_token
        when "use"
          run_config_profile_use
        when "current"
          run_config_profile_current
        when "configure"
          run_config_profile_configure
        else
          raise "Unsupported config profile command: #{subcommand}"
        end
      end

      def run_config_profile_list
        profiles = config_store.profile_names
        current = selected_profile_name
        saved = config_store.current_profile_name

        if profiles.empty?
          puts "No profiles configured"
          return
        end

        puts "Profiles:"
        profiles.each do |name|
          marker = case name
                   when current then " (current)"
                   when saved then " (saved)"
                   else ""
                   end
          puts "  #{name}#{marker}"
        end
      end

      def run_config_profile_show
        name = @argv.shift
        if name.nil? || help_flag?(name) || help_requested?
          puts "Usage: opsd config profile show <profile>"
          show_available_profiles
          puts profile_show_hint
          return
        end

        profile = config_store.profile(name)
        raise "Profile not found: #{name}" if profile.nil?

        status = case name
                 when selected_profile_name then "current"
                 when config_store.current_profile_name then "saved"
                 else "available"
                 end
        puts "Profile: #{name}"
        puts "Status: #{status}"
        profile.each do |key, value|
          display = %w[provider region].include?(key) ? value : "[redacted]"
          puts "  #{key}: #{display}"
        end
        warn_legacy_token(profile)
      end

      def run_config_profile_create
        name = @argv.shift
        if help_flag?(name) || help_requested? || placeholder_profile_name?(name)
          puts "Usage: opsd config profile create <profile>"
          puts profile_creation_hint
          return
        end

        if name.nil? || name.empty?
          puts "Usage: opsd config profile create <profile>"
          puts profile_creation_hint
          return
        end

        if config_store.profile(name)
          raise "Profile already exists: #{name}. Use `opsd config profile edit #{name}` to update it."
        end

        write_profile_values(name, create_default: true)
      end

      def run_config_profile_edit
        name = @argv.shift
        if name.nil? || help_flag?(name) || help_requested?
          puts "Usage: opsd config profile edit <profile>"
          show_available_profiles
          puts profile_edit_hint
          return
        end

        if config_store.profile(name).nil?
          available = config_store.profile_names
          suffix = available.empty? ? "" : ". Available profiles: #{available.join(', ')}"
          raise "Profile not found: #{name}#{suffix}. Use `opsd config profile create #{name}` to add it."
        end

        write_profile_values(name, create_default: false)
      end

      def run_config_profile_configure
        name = @argv.shift
        return run_config_profile_create if name.nil? || help_flag?(name) || help_requested?

        write_profile_values(name, create_default: false, legacy_configure: true)
      end

      def run_config_profile_remove_token
        name = @argv.shift
        usage = "Usage: opsd config profile remove-token <profile>"
        return puts(usage) if name.nil? || help_flag?(name) || help_requested?
        raise usage unless @argv.empty?

        profile = config_store.profile(name)
        raise "Profile not found: #{name}" unless profile
        return puts("No saved token in this profile.") unless profile.key?("token")

        config_store.unset_profile_value(name, "token")
        puts "Removed the local token. This does not revoke it at the provider."
      end

      def write_profile_values(name, create_default:, legacy_configure: false)
        require_relative "../wizard_catalog"

        raise "Expected a profile name with no additional options." if name.start_with?("--") || !@argv.empty?

        profile = config_store.profile(name) || {}
        default_provider = profile["provider"] || "digitalocean"
        print "Provider [#{default_provider}]: "
        provider = $stdin.gets.to_s.strip
        region_field = WizardCatalog.field("region")
        puts "Available regions: #{region_field.fetch(:choices).join(', ')}"
        region = prompt_profile_region(profile["region"] || region_field.fetch(:default), region_field.fetch(:choices),
                                       explicit_provider: !provider.empty?)
        provider = default_provider if provider.empty?
        config_store.set_profile_values(name, { "provider" => provider, "region" => region })

        puts legacy_configure ? "Profile configured: #{name}" : (create_default ? "Profile created: #{name}" : "Profile updated: #{name}")
        puts "Config file: #{display_path(config_store.path)}"
        print_deployment_help(provider)
        warn_legacy_token(profile)
      end

      def warn_legacy_token(profile)
        return unless profile.key?("token")

        puts "This profile contains an unused plaintext token. Remove it with `opsd config profile remove-token <profile>`."
      end

      def run_config_profile_use
        name = @argv.shift
        if name.nil? || help_flag?(name) || help_requested?
          puts config_profile_use_usage
          show_available_profiles
          puts profile_use_hint
          return
        end

        if config_store.profile(name).nil?
          available = config_store.profile_names
          suffix = available.empty? ? "" : ". Available profiles: #{available.join(', ')}"
          raise "Profile not found: #{name}#{suffix}"
        end

        # Resolve the override before persisting a selection so a failed use is read-only.
        current = selected_profile_name(saved: name)
        config_store.set_current_profile(name)
        print_current_profile(current)
      end

      def run_config_profile_current
        return puts(config_profile_current_usage) if help_requested?

        name = selected_profile_name
        return puts("No current profile selected") unless name

        print_current_profile(name)
      end

      def print_current_profile(name)
        profile = config_store.profile(name)
        puts "Current profile: #{name}"
        if profile_override
          puts "Source: OPSD_PROFILE"
          puts "Saved profile: #{config_store.current_profile_name || '(none)'}"
        end
        puts "Provider: #{profile['provider']}" if profile["provider"]
        puts "Region: #{profile['region']}" if profile["region"]
        puts "Config file: #{display_path(config_store.path)}"
      end

      def profile_creation_hint
        "Type a new profile name; replace profile-name with your own value."
      end

      def profile_edit_hint
        "Type an existing profile name to edit it."
      end

      def profile_show_hint
        "Type an existing profile name to inspect it."
      end

      def profile_use_hint
        "Type an existing profile name to activate it."
      end

      def placeholder_profile_name?(value)
        %w[name profile-name].include?(value)
      end

      def prompt_profile_region(default, choices, explicit_provider:)
        print "Region [#{default}]: "
        region = $stdin.gets.to_s.strip
        # Legacy CI sends an explicit provider, a blank line and a region.
        # EOF selects the default. Two blank defaults and TTY input finish immediately.
        if region.empty? && explicit_provider && !$stdin.tty?
          region = $stdin.gets.to_s.strip
        end
        region = default if region.empty?

        # Never echo or persist a credential sent in the old token position.
        raise "Choose a listed region. Profiles do not accept API tokens." unless choices.include?(region)

        region
      end

      def print_deployment_help(provider)
        return unless provider == "digitalocean"

        require_relative "../deployment_help"

        puts
        puts "OPSd needs no cloud credentials to generate the stack."
        puts "OpenTofu or Terraform reads the DigitalOcean API token from TF_VAR_digitalocean_token."
        puts "In the initialized stack directory, check the backend and workspace before planning."
        puts "For a local plan in Bash or Zsh, paste this block and enter the token at the hidden prompt."
        puts "For Terraform, replace tofu with terraform."
        puts DeploymentHelp::DIGITALOCEAN_PLAN
        puts
        puts "In CI, map the protected secret DIGITALOCEAN_TOKEN to TF_VAR_digitalocean_token for the plan step."
        puts "See the generated README.md for GitHub Actions and GitLab CI examples."
        puts "Keep the token out of manifests, variable files and Git."
      end

      def show_available_profiles
        profiles = config_store.profile_names
        if profiles.empty?
          puts "No profiles configured"
          return
        end

        puts "Available profiles:"
        profiles.each do |profile|
          puts "  #{profile}"
        end
      end

      def profile_override
        value = ENV["OPSD_PROFILE"].to_s.strip
        value unless value.empty?
      end

      def selected_profile_name(saved: config_store.current_profile_name)
        override = profile_override
        name = override || saved
        return name if name.nil? || config_store.profile(name)

        if override
          raise "Profile not found: #{name}. Set OPSD_PROFILE to an existing profile or unset OPSD_PROFILE."
        end

        raise "Saved profile not found: #{name}. Select an existing profile with `opsd config profile use <profile>`."
      end

      def selected_profile_provider
        profile_name = selected_profile_name
        return nil if profile_name.nil?

        config_store.profile_value(profile_name, "provider")
      end
    end
  end
end
