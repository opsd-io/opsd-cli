# frozen_string_literal: true

require "fileutils"
require "pathname"
require "tempfile"
require "yaml"

module OPSd
  class ConfigStore
    SUPPORTED_PROVIDERS = %w[digitalocean aws azure gcp].freeze

    def initialize(workspace_root:, supported_providers: SUPPORTED_PROVIDERS)
      raise "workspace_root is required" if workspace_root.nil? || workspace_root.to_s.empty?

      @config_dir = Pathname(workspace_root).expand_path.join(".opsd")
      @config_path = @config_dir.join("config")
      @supported_providers = Array(supported_providers).map(&:to_s)
    end

    def profile_names
      profiles.keys.sort
    end

    def profile(profile_name)
      entry = profiles[profile_name.to_s]
      return nil if entry.nil?
      unless entry.is_a?(Hash) && %w[region provider token].all? { |key| entry[key].nil? || entry[key].is_a?(String) }
        raise "Invalid profile fields in #{@config_path}. Check the profile configuration."
      end

      # Expose only the presence of legacy tokens to consumers.
      entry["token"] = "[redacted]" if entry.key?("token")
      entry
    end

    def profile_value(profile_name, key)
      return nil if key.to_s == "token"

      profile(profile_name)&.[](key.to_s)
    end

    def current_profile_name
      value = values["current_profile"]
      value.to_s.strip.empty? ? nil : value.to_s
    end

    def set_current_profile(profile_name)
      profile_name = normalize_profile_name(profile_name)
      raise "Profile not found: #{profile_name}" if profile(profile_name).nil?

      persisted = values
      persisted["current_profile"] = profile_name
      write_values(persisted)
    end

    def unset_current_profile
      persisted = values
      persisted.delete("current_profile")
      write_values(persisted)
    end

    def ensure_profile(profile_name)
      profile_name = normalize_profile_name(profile_name)
      persisted = values
      persisted["profiles"] ||= {}
      persisted["profiles"][profile_name] ||= {}
      write_values(persisted)
      profile(profile_name)
    end

    def set_profile_value(profile_name, key, value)
      set_profile_values(profile_name, { key.to_s => value })
    end

    def set_profile_values(profile_name, fields)
      profile_name = normalize_profile_name(profile_name)
      fields.each { |key, value| validate_profile_value!(key, value) }

      persisted = values
      persisted["profiles"] ||= {}
      persisted["profiles"][profile_name] ||= {}
      persisted["profiles"][profile_name].merge!(fields)
      write_values(persisted)
    end

    def unset_profile_value(profile_name, key)
      profile_name = normalize_profile_name(profile_name)
      key = key.to_s

      persisted = values
      profiles = persisted["profiles"] || {}
      profile_data = profiles[profile_name]
      return unless profile_data.is_a?(Hash)

      profile_data.delete(key)
      profiles.delete(profile_name) if profile_data.empty? && key != "token"
      persisted["profiles"] = profiles
      persisted.delete("current_profile") if persisted["current_profile"] == profile_name && !profiles.key?(profile_name)
      write_values(persisted)
    end

    def delete_profile(profile_name)
      profile_name = normalize_profile_name(profile_name)

      persisted = values
      profiles = persisted["profiles"] || {}
      profiles.delete(profile_name)
      persisted["profiles"] = profiles
      persisted.delete("current_profile") if persisted["current_profile"] == profile_name
      write_values(persisted)
    end

    def path
      @config_path
    end

    private

    def values
      return {} unless @config_dir.exist? || @config_dir.symlink?

      secure_directory!
      return {} unless @config_path.exist? || @config_path.symlink?
      raise "Expected a regular profile configuration file" if @config_path.symlink? || !@config_path.file?

      text = File.open(@config_path, File::RDONLY | File::NOFOLLOW) do |file|
        stat = file.stat
        raise "Expected a private profile configuration file" unless stat.file? && stat.nlink == 1

        file.chmod(0o600) unless (stat.mode & 0o777) == 0o600
        file.read
      end
      data = YAML.safe_load(text)
      return {} if data.nil?
      return data if data.is_a?(Hash)

      parse_legacy_values(text)
    rescue Psych::Exception
      raise "Invalid profile configuration in #{@config_path}. Check the YAML syntax."
    end

    def secure_directory!
      stat = @config_dir.lstat
      raise "Expected a private .opsd directory" unless stat.directory?

      @config_dir.chmod(0o700) unless (stat.mode & 0o777) == 0o700
    end

    def write_values(persisted)
      FileUtils.mkdir_p(@config_dir, mode: 0o700) unless @config_dir.exist? || @config_dir.symlink?
      secure_directory!
      Tempfile.create("config", @config_dir) do |file|
        file.chmod(0o600)
        file.write(YAML.dump(sorted_hash(persisted)))
        file.close
        File.rename(file.path, @config_path)
      end
    end

    def profiles
      raw_profiles = values.fetch("profiles", {})
      return {} unless raw_profiles.is_a?(Hash)

      raw_profiles.transform_keys(&:to_s)
    end

    def sorted_hash(hash)
      hash.each_with_object({}) do |(key, value), memo|
        memo[key] =
          case value
          when Hash
            sorted_hash(value)
          else
            value
          end
      end.sort_by { |key, _value| key.to_s }.to_h
    end

    def normalize_profile_name(profile_name)
      profile_name = profile_name.to_s.strip
      raise "Profile name is required" if profile_name.empty?

      profile_name
    end

    def validate_profile_value!(key, value)
      raise "Profiles accept only provider and region." unless %w[provider region].include?(key)
      return unless key == "provider"

      unless @supported_providers.include?(value)
        raise "Unsupported provider: #{value}. Allowed values: #{@supported_providers.join(', ')}"
      end
    end

    def parse_legacy_values(text)
      text.to_s.lines.each_with_object({}) do |line, memo|
        stripped = line.strip
        next if stripped.empty? || stripped.start_with?("#")

        key, value = stripped.split("=", 2).map { |part| part&.strip }
        next if key.nil? || key.empty? || value.nil?

        memo[key] = value
      end
    end
  end
end
