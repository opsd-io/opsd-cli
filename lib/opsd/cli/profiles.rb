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

        config_store.ensure_profile(name)

        write_profile_values(name, create_default: false, legacy_configure: true)
      end

      def write_profile_values(name, create_default:, legacy_configure: false)
        require_relative "../wizard_catalog"

        profile = config_store.profile(name) || {}
        provider_default = profile["provider"] || "digitalocean"
        region_default = profile["region"] || WizardCatalog.field("region").fetch(:default)

        answers = {}
        answers["provider"] = prompt_profile_field(
          "Provider",
          default: provider_default,
          hint: nil
        )

        token_hint = if profile["token"].to_s.empty?
                       "Press Enter to leave the token blank for local validation and rendering."
                     else
                       "Press Enter to keep the existing token."
                     end
        answers["token"] = prompt_profile_field(
          "API token",
          default: nil,
          hint: token_hint,
          sensitive: true
        )

        answers["region"] = prompt_profile_field(
          "Region",
          default: region_default,
          hint: "Available regions: #{WizardCatalog.field('region').fetch(:choices).join(', ')}"
        )

        answers.each do |key, value|
          next if value.nil? || value.empty?

          config_store.set_profile_value(name, key, value)
        end

        puts legacy_configure ? "Profile configured: #{name}" : (create_default ? "Profile created: #{name}" : "Profile updated: #{name}")
        puts "Config file: #{display_path(config_store.path)}"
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

      def prompt_profile_field(label, default:, hint:, sensitive: false)
        puts hint if hint
        prompt = default.nil? ? "#{label}: " : "#{label} [#{default}]: "
        response = if sensitive && $stdin.tty?
                     read_hidden_input(prompt)
                   else
                     print prompt
                     $stdin.gets
                   end
        return default if response.nil?

        value = response.strip
        return default if value.empty? && !default.nil?

        value
      end

      def read_hidden_input(prompt)
        require "io/console"

        $stdin.noecho do
          print prompt
          $stdout.flush
          $stdin.gets
        end
      ensure
        puts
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
