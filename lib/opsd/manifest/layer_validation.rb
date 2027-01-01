# frozen_string_literal: true

require_relative "application_validation"

module OPSd
  class Manifest
    module LayerValidation
      include ApplicationValidation

      private

      def validate_v2_layers(layers)
        return ["spec.layers must be a mapping"] unless layers.is_a?(Hash)

        allowed_layers = KUBERNETES_LAYERS.map { |layer| layer["id"] }
        errors = []
        layers.each do |name, config|
          prefix = "spec.layers.#{name}"
          errors << "#{prefix} is not supported" unless allowed_layers.include?(name.to_s)
          unless config.is_a?(Hash)
            errors << "#{prefix} must be a mapping"
            next
          end

          errors << "#{prefix}.enabled is required" unless config.key?("enabled")
          unless [true, false].include?(config["enabled"])
            errors << "#{prefix}.enabled must be a boolean"
          end
          errors << "#{prefix}.components must be a mapping" if config.key?("components") && !config["components"].is_a?(Hash)
          next unless config["components"].is_a?(Hash)

          config["components"].each do |component_id, component_config|
            component_prefix = "#{prefix}.components.#{component_id}"
            errors << "#{component_prefix} must be a DNS-like component identifier" unless component_id.to_s.match?(KUBERNETES_COMPONENT_ID_PATTERN)
            errors.concat(validate_v2_component(component_config, component_prefix, layer_enabled: config["enabled"] == true))
            case [name, component_id]
            when ["applications", "web-app"] then errors.concat(validate_web_apps(component_config, component_prefix))
            when ["infrastructure", "bastion"] then errors.concat(validate_v2_bastion_component(component_config, component_prefix))
            when ["infrastructure", "gateway-api"] then errors.concat(validate_v2_gateway_api_component(component_config, component_prefix))
            when ["infrastructure", "external-dns"] then errors.concat(validate_v2_external_dns_component(component_config, component_prefix))
            end
          end
        end
        errors
      end

      def validate_v2_component(component, prefix, layer_enabled:)
        return ["#{prefix} must be a mapping"] unless component.is_a?(Hash)

        errors = []
        component.each_key do |key|
          errors << "#{prefix}.#{key} is not supported" unless KUBERNETES_COMPONENT_KEYS.include?(key.to_s)
        end
        errors << "#{prefix}.enabled is required" unless component.key?("enabled")
        errors << "#{prefix}.enabled must be a boolean" unless [true, false].include?(component["enabled"])
        errors << "#{prefix}.values must be a mapping" if component.key?("values") && !component["values"].is_a?(Hash)
        unless layer_enabled
          errors << "#{prefix}.enabled must be false when its layer is disabled" if component["enabled"] == true
        end

        overrides = component["provider_overrides"]
        if component.key?("provider_overrides") && !overrides.is_a?(Hash)
          errors << "#{prefix}.provider_overrides must be a mapping"
        elsif overrides.is_a?(Hash)
          overrides.each do |provider_name, override|
            provider_prefix = "#{prefix}.provider_overrides.#{provider_name}"
            errors << "#{provider_prefix} uses an unsupported provider" unless @supported_providers.include?(provider_name.to_s)
            errors << "#{provider_prefix} must be a mapping" unless override.is_a?(Hash)
            next unless override.is_a?(Hash)

            override.each_key do |key|
              errors << "#{provider_prefix}.#{key} is not supported" unless key.to_s == "values"
            end
            errors << "#{provider_prefix}.values is required" unless override.key?("values")
            errors << "#{provider_prefix}.values must be a mapping" if override.key?("values") && !override["values"].is_a?(Hash)
          end
        end

        errors
      end

      def validate_v2_bastion_component(component, prefix)
        return [] unless component.is_a?(Hash) && component["values"].is_a?(Hash)

        values = component["values"]
        errors = []
        allowed_keys = %w[size image user digitalocean_keys authorized_keys ssh_allow_cidrs control_plane_cidrs egress_preset]
        values.each_key do |key|
          errors << "#{prefix}.values.#{key} is not supported" unless allowed_keys.include?(key.to_s)
        end

        %w[size image user egress_preset].each do |key|
          errors << "#{prefix}.values.#{key} must be a non-empty string" if values.key?(key) && !non_empty_string?(values[key])
        end
        if values.key?("egress_preset") && !SUPPORTED_EGRESS_PRESETS.include?(values["egress_preset"].to_s)
          errors << "#{prefix}.values.egress_preset must be one of: #{SUPPORTED_EGRESS_PRESETS.join(', ')}"
        end

        %w[ssh_allow_cidrs control_plane_cidrs].each do |key|
          errors << "#{prefix}.values.#{key} must be an array" if values.key?(key) && !values[key].is_a?(Array)
        end

        errors.concat(validate_v2_bastion_keys(values["digitalocean_keys"], "#{prefix}.values.digitalocean_keys", reference: true)) if values.key?("digitalocean_keys")
        errors.concat(validate_v2_bastion_keys(values["authorized_keys"], "#{prefix}.values.authorized_keys", reference: false)) if values.key?("authorized_keys")
        errors
      end

      def validate_v2_gateway_api_component(component, prefix)
        return [] unless component.is_a?(Hash)

        profiles = component_values(component)
        errors = validate_gateway_profile_names(profiles, prefix)
        profile_enabled, tls_enabled = validate_gateway_profiles(profiles, prefix, errors)
        acme = profiles["acme"]
        validate_gateway_acme_profile(acme, prefix, errors) if profiles.key?("acme")

        if tls_enabled && !acme.is_a?(Hash)
          errors << "#{prefix}.values.acme is required when a Gateway profile has a hostname"
        end
        if profile_enabled && component["enabled"] != true
          errors << "#{prefix}.enabled must be true when a Gateway profile is enabled"
        end
        return errors unless component["enabled"] == true

        errors << "#{prefix} is supported only for the digitalocean provider" unless provider == "digitalocean"
        errors.concat(validate_gateway_network(primary_kubernetes_config, prefix))
      end

      def validate_gateway_profile_names(profiles, prefix)
        errors = []
        profiles.each_key do |profile|
          errors << "#{prefix}.values.#{profile} is not supported" unless %w[public private acme].include?(profile.to_s)
        end
        errors
      end

      def validate_gateway_profiles(profiles, prefix, errors)
        profile_enabled = false
        tls_enabled = false
        %w[public private].each do |profile|
          enabled, tls = validate_gateway_profile(profiles[profile], "#{prefix}.values.#{profile}", errors)
          profile_enabled ||= enabled
          tls_enabled ||= tls
        end
        [profile_enabled, tls_enabled]
      end

      def validate_gateway_profile(profile_config, profile_prefix, errors)
        return [false, false] if profile_config.nil?
        unless profile_config.is_a?(Hash)
          errors << "#{profile_prefix} must be a mapping"
          return [false, false]
        end

        validate_gateway_profile_fields(profile_config, profile_prefix, errors)
        enabled = profile_config["enabled"] == true
        [enabled, enabled && !blank?(profile_config["hostname"])]
      end

      def validate_gateway_profile_fields(profile_config, profile_prefix, errors)
        profile_config.each_key do |key|
          errors << "#{profile_prefix}.#{key} is not supported" unless %w[enabled hostname tls_secret_name].include?(key.to_s)
        end
        validate_gateway_profile_values(profile_config, profile_prefix, errors)
        validate_gateway_profile_dependencies(profile_config, profile_prefix, errors)
      end

      def validate_gateway_profile_values(profile_config, profile_prefix, errors)
        if profile_config.key?("enabled") && ![true, false].include?(profile_config["enabled"])
          errors << "#{profile_prefix}.enabled must be a boolean"
        end
        if profile_config.key?("hostname") && !valid_dns_name?(profile_config["hostname"])
          errors << "#{profile_prefix}.hostname must be a valid DNS hostname"
        end
        if profile_config.key?("tls_secret_name") && !valid_kubernetes_name?(profile_config["tls_secret_name"])
          errors << "#{profile_prefix}.tls_secret_name must be a valid Kubernetes resource name"
        end
      end

      def validate_gateway_profile_dependencies(profile_config, profile_prefix, errors)
        if profile_config.key?("hostname") && profile_config["enabled"] != true
          errors << "#{profile_prefix}.hostname requires the Gateway profile to be enabled"
        end
        if profile_config.key?("tls_secret_name") && blank?(profile_config["hostname"])
          errors << "#{profile_prefix}.tls_secret_name requires hostname"
        end
      end

      def validate_gateway_acme_profile(acme, prefix, errors)
        acme_prefix = "#{prefix}.values.acme"
        unless acme.is_a?(Hash)
          errors << "#{acme_prefix} must be a mapping"
          return
        end

        acme.each_key do |key|
          errors << "#{acme_prefix}.#{key} is not supported" unless %w[email server dns_token_secret_name].include?(key.to_s)
        end
        errors << "#{acme_prefix}.email must be a valid email address" unless acme["email"].to_s.match?(/\A[^\s@]+@[^\s@]+\.[^\s@]+\z/)
        errors << "#{acme_prefix}.server must be production or staging" if acme.key?("server") && !%w[production staging].include?(acme["server"])
        return unless acme.key?("dns_token_secret_name") && !valid_kubernetes_name?(acme["dns_token_secret_name"])

        errors << "#{acme_prefix}.dns_token_secret_name must be a valid Kubernetes resource name"
      end

      def validate_gateway_network(config, prefix)
        errors = []
        version = config["kubernetes_version"].to_s
        match = version.match(/\A(\d+)\.(\d+)(?:\.\d+(?:[-+][0-9A-Za-z.-]+)?)?\z/)
        if match.nil? || match[1].to_i < 1 || (match[1].to_i == 1 && match[2].to_i < 33)
          errors << "#{prefix} requires spec.compute_groups[0].config.kubernetes_version to be an explicit version 1.33 or later"
        end
        unless config.key?("cluster_subnet") || config.key?("service_subnet")
          errors << "#{prefix} requires cluster_subnet and service_subnet for VPC-native networking"
        end
        errors
      end

      def validate_v2_external_dns_component(component, prefix)
        return [] unless component.is_a?(Hash)

        values = component_values(component)
        errors = []
        if component["enabled"] == true && provider != "digitalocean"
          errors << "#{prefix} is currently supported only for the digitalocean provider"
        end
        values.each_key do |key|
          errors << "#{prefix}.values.#{key} is not supported" unless %w[domain_filters txt_owner_id token_secret_name policy].include?(key.to_s)
        end

        domains = values["domain_filters"]
        if component["enabled"] == true && (!domains.is_a?(Array) || domains.empty?)
          errors << "#{prefix}.values.domain_filters must be a non-empty array"
        elsif domains.is_a?(Array)
          domains.each_with_index do |domain, index|
            errors << "#{prefix}.values.domain_filters[#{index}] must be a valid DNS domain" unless valid_dns_name?(domain) && !domain.start_with?("*.")
          end
          errors << "#{prefix}.values.domain_filters must not contain duplicates" unless domains.uniq == domains
        end
        owner_id = values["txt_owner_id"]
        if component["enabled"] == true || values.key?("txt_owner_id")
          errors << "#{prefix}.values.txt_owner_id must be a unique DNS-like identifier (1-63 characters)" unless owner_id.is_a?(String) && owner_id.length.between?(1, 63) && owner_id.match?(/\A[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?\z/i)
        end
        if values.key?("token_secret_name") && !valid_kubernetes_name?(values["token_secret_name"])
          errors << "#{prefix}.values.token_secret_name must be a valid Kubernetes resource name"
        end
        if values.key?("policy") && !%w[create-only upsert-only sync].include?(values["policy"])
          errors << "#{prefix}.values.policy must be create-only, upsert-only, or sync"
        end
        errors
      end

      def valid_dns_name?(value)
        return false unless value.is_a?(String)

        name = value.to_s
        return false if name.length > 253 || name.empty? || name.end_with?(".")
        name = name.delete_prefix("*.")
        return false if name.include?("*")

        name.split(".").all? do |label|
          label.length.between?(1, 63) && label.match?(/\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\z/i)
        end
      end

      def valid_kubernetes_name?(value)
        return false unless value.is_a?(String)

        value.to_s.match?(/\A[a-z0-9](?:[-a-z0-9]*[a-z0-9])?\z/) && value.to_s.length <= 253
      end

      def validate_v2_bastion_keys(keys, prefix, reference:)
        return ["#{prefix} must be an array"] unless keys.is_a?(Array)

        keys.each_with_index.flat_map do |entry, index|
          entry_prefix = "#{prefix}[#{index}]"
          unless entry.is_a?(Hash)
            next ["#{entry_prefix} must be a mapping"]
          end

          errors = []
          allowed_keys = reference ? %w[ref description] : %w[key description]
          entry.each_key do |key|
            errors << "#{entry_prefix}.#{key} is not supported" unless allowed_keys.include?(key.to_s)
          end
          required_key = reference ? "ref" : "key"
          errors << "#{entry_prefix}.#{required_key} must be a non-empty string" unless non_empty_string?(entry[required_key])
          errors << "#{entry_prefix}.description must be a string" if entry.key?("description") && !entry["description"].is_a?(String)
          errors
        end
      end
    end
  end
end
