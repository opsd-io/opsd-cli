# frozen_string_literal: true

require "ipaddr"

module OPSd
  class Manifest
    module LayerValidation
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
            next unless name.to_s == "infrastructure"

            case component_id.to_s
            when "bastion" then errors.concat(validate_v2_bastion_component(component_config, component_prefix))
            when "gateway-api" then errors.concat(validate_v2_gateway_api_component(component_config, component_prefix))
            when "external-dns" then errors.concat(validate_v2_external_dns_component(component_config, component_prefix))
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

        errors = []
        profiles = component_values(component)
        profiles.each_key do |profile|
          errors << "#{prefix}.values.#{profile} is not supported" unless %w[public private acme].include?(profile.to_s)
        end

        profile_enabled = false
        tls_enabled = false
        %w[public private].each do |profile|
          profile_prefix = "#{prefix}.values.#{profile}"
          profile_config = profiles[profile]
          next if profile_config.nil?

          unless profile_config.is_a?(Hash)
            errors << "#{profile_prefix} must be a mapping"
            next
          end
          profile_config.each_key do |key|
            errors << "#{profile_prefix}.#{key} is not supported" unless %w[enabled hostname tls_secret_name].include?(key.to_s)
          end
          if profile_config.key?("enabled") && ![true, false].include?(profile_config["enabled"])
            errors << "#{profile_prefix}.enabled must be a boolean"
          end
          if profile_config.key?("hostname") && !valid_dns_name?(profile_config["hostname"])
            errors << "#{profile_prefix}.hostname must be a valid DNS hostname"
          end
          if profile_config.key?("tls_secret_name") && !valid_kubernetes_name?(profile_config["tls_secret_name"])
            errors << "#{profile_prefix}.tls_secret_name must be a valid Kubernetes resource name"
          end
          if profile_config.key?("hostname") && profile_config["enabled"] != true
            errors << "#{profile_prefix}.hostname requires the Gateway profile to be enabled"
          end
          if profile_config.key?("tls_secret_name") && blank?(profile_config["hostname"])
            errors << "#{profile_prefix}.tls_secret_name requires hostname"
          end
          if profile_config["enabled"] == true
            profile_enabled = true
            tls_enabled = true unless blank?(profile_config["hostname"])
          end
        end

        acme = profiles["acme"]
        if profiles.key?("acme")
          if !acme.is_a?(Hash)
            errors << "#{prefix}.values.acme must be a mapping"
          else
            acme.each_key do |key|
              errors << "#{prefix}.values.acme.#{key} is not supported" unless %w[email server dns_token_secret_name].include?(key.to_s)
            end
            errors << "#{prefix}.values.acme.email must be a valid email address" unless acme["email"].to_s.match?(/\A[^\s@]+@[^\s@]+\.[^\s@]+\z/)
            errors << "#{prefix}.values.acme.server must be production or staging" if acme.key?("server") && !%w[production staging].include?(acme["server"])
            if acme.key?("dns_token_secret_name") && !valid_kubernetes_name?(acme["dns_token_secret_name"])
              errors << "#{prefix}.values.acme.dns_token_secret_name must be a valid Kubernetes resource name"
            end
          end
        end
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

      def validate_gateway_network(config, prefix)
        errors = []
        version = config["kubernetes_version"].to_s
        match = version.match(/\A(\d+)\.(\d+)(?:\.\d+(?:[-+][0-9A-Za-z.-]+)?)?\z/)
        if match.nil? || match[1].to_i < 1 || (match[1].to_i == 1 && match[2].to_i < 33)
          errors << "#{prefix} requires spec.compute_groups[0].config.kubernetes_version to be an explicit version 1.33 or later"
        end
        %w[cluster_subnet service_subnet].each do |key|
          errors << "#{prefix} requires spec.compute_groups[0].config.#{key} for VPC-native networking" if blank?(config[key])
        end

        subnets = %w[cluster_subnet service_subnet].filter_map do |key|
          next if blank?(config[key])

          subnet = ipv4_cidr(config[key])
          if subnet.nil? || !private_ipv4_cidr?(subnet)
            errors << "spec.compute_groups[0].config.#{key} must be an RFC 1918 IPv4 CIDR"
            next
          end
          [key, subnet]
        end.to_h
        cluster_subnet = subnets["cluster_subnet"]
        service_subnet = subnets["service_subnet"]
        if cluster_subnet && service_subnet && cidr_overlaps?(cluster_subnet, service_subnet)
          errors << "spec.compute_groups[0].config.cluster_subnet must not overlap service_subnet"
        end
        vpc_subnet = ipv4_cidr(config["vpc_ip_range"]) unless blank?(config["vpc_ip_range"])
        if !blank?(config["vpc_ip_range"]) && vpc_subnet.nil?
          errors << "spec.compute_groups[0].config.vpc_ip_range must be an IPv4 CIDR"
        elsif vpc_subnet && !private_ipv4_cidr?(vpc_subnet)
          errors << "spec.compute_groups[0].config.vpc_ip_range must be an RFC 1918 IPv4 CIDR"
        elsif vpc_subnet && [cluster_subnet, service_subnet].compact.any? { |subnet| cidr_overlaps?(vpc_subnet, subnet) }
          errors << "spec.compute_groups[0].config VPC-native subnets must not overlap vpc_ip_range"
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

      def ipv4_cidr(value)
        return unless value.is_a?(String) && value.include?("/")

        subnet = IPAddr.new(value)
        subnet.ipv4? ? subnet : nil
      rescue IPAddr::InvalidAddressError
        nil
      end

      def private_ipv4_cidr?(subnet)
        private_ranges = [IPAddr.new("10.0.0.0/8"), IPAddr.new("172.16.0.0/12"), IPAddr.new("192.168.0.0/16")]
        range = subnet.to_range
        private_ranges.any? { |private_range| private_range.include?(range.begin) && private_range.include?(range.end) }
      end

      def cidr_overlaps?(left, right)
        left_range = left.to_range
        right_range = right.to_range
        left_range.begin <= right_range.end && right_range.begin <= left_range.end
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
