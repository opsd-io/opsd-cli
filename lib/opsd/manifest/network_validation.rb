# frozen_string_literal: true

require "ipaddr"

module OPSd
  class Manifest
    module NetworkValidation
      PRIVATE_NETWORKS = %w[10.0.0.0/8 172.16.0.0/12 192.168.0.0/16].map { |cidr| IPAddr.new(cidr) }.freeze

      private

      def validate_doks_subnets(config, prefix)
        return [] unless config.key?("cluster_subnet") || config.key?("service_subnet")

        errors = []
        keys = %w[cluster_subnet service_subnet]
        keys << "vpc_ip_range" if config.key?("vpc_ip_range")
        networks = keys.filter_map do |key|
          network = private_ipv4_network(config[key])
          if network
            [key, network]
          else
            errors << "#{prefix}.#{key} must be an RFC 1918 IPv4 CIDR when using VPC-native networking"
            nil
          end
        end
        networks.combination(2) do |(key, network), (other_key, other_network)|
          if network.include?(other_network) || other_network.include?(network)
            errors << "#{prefix}.#{key} must not overlap #{other_key}"
          end
        end
        errors
      end

      def private_ipv4_network(value)
        return unless value.is_a?(String)

        network = IPAddr.new(value)
        # IPAddr also accepts host bits and dotted masks. Require a network in CIDR notation.
        return unless value == "#{network}/#{network.prefix}"

        network if PRIVATE_NETWORKS.any? { |range| range.include?(network) }
      rescue IPAddr::InvalidAddressError
        nil
      end

      def validate_v2_dns_settings(dns, prefix, allow_target_ref: false, node_ids: [])
        errors = []
        errors << "#{prefix} must be a mapping" if dns && !dns.is_a?(Hash)
        return errors unless dns.is_a?(Hash)

        if dns["enabled"] == true
          manage_zone = dns.fetch("manage_zone", true)
          errors << "#{prefix}.record is required when dns is enabled" if blank?(dns["record"])
          if manage_zone == false
            errors << "#{prefix}.domain is required when dns is enabled and manage_zone is false" if blank?(dns["domain"])
          end
        end

        errors.concat(validate_v2_dns_target_ref("#{prefix}.target_ref", dns["target_ref"], node_ids, allow_target_ref:))

        if dns.key?("records")
          if !dns["records"].is_a?(Array)
            errors << "#{prefix}.records must be an array"
          else
            errors.concat(validate_v2_dns_records(dns["records"], "#{prefix}.records", allow_target_ref:, node_ids:))
          end
        end

        errors
      end

      def validate_v2_dns_records(records, prefix, allow_target_ref: false, node_ids: [])
        records.each_with_index.flat_map do |record, index|
          record_prefix = "#{prefix}[#{index}]"
          errors = []
          unless record.is_a?(Hash)
            errors << "#{record_prefix} must be a mapping"
            next errors
          end

          %w[type name].each do |key|
            errors << "#{record_prefix}.#{key} is required" if blank?(record[key])
          end

          if record["type"] == "A"
            if blank?(record["value"]) && blank?(record["target_ref"])
              errors << "#{record_prefix}.value or target_ref is required for A records"
            end
          else
            errors << "#{record_prefix}.value is required" if blank?(record["value"])
            errors << "#{record_prefix}.target_ref is not supported for #{record["type"]} records" unless blank?(record["target_ref"])
          end

          errors << "#{record_prefix}.priority is required for MX records" if record["type"] == "MX" && blank?(record["priority"])

          %w[ttl priority port weight flags].each do |key|
            if record.key?(key) && !positive_integer?(record[key])
              errors << "#{record_prefix}.#{key} must be a positive integer when set"
            end
          end
          errors.concat(validate_v2_dns_target_ref("#{record_prefix}.target_ref", record["target_ref"], node_ids, allow_target_ref:))
          errors
        end
      end

      def validate_v2_dns_target_ref(prefix, target_ref, node_ids, allow_target_ref:)
        return [] if blank?(target_ref)
        return ["#{prefix} is not supported here"] unless allow_target_ref
        return ["#{prefix} must be a string"] unless target_ref.is_a?(String)
        return [] if node_ids.include?(target_ref)

        ["#{prefix} references unknown node=#{target_ref}"]
      end

      def validate_v2_load_balancers(load_balancers)
        load_balancers.each_with_index.flat_map do |load_balancer, index|
          prefix = "spec.load_balancers[#{index}]"
          errors = []
          unless load_balancer.is_a?(Hash)
            errors << "#{prefix} must be a mapping"
            next errors
          end

          errors << "#{prefix}.id is required" if blank?(load_balancer["id"])
          visibility = load_balancer["visibility"]
          errors << "#{prefix}.visibility must be one of: public, private" unless %w[public private].include?(visibility)
          if load_balancer.key?("forwarding_rules")
            if !load_balancer["forwarding_rules"].is_a?(Array)
              errors << "#{prefix}.forwarding_rules must be an array"
            elsif load_balancer["forwarding_rules"].empty?
              errors << "#{prefix}.forwarding_rules must not be empty when set"
            else
              errors.concat(validate_v2_load_balancer_forwarding_rules(load_balancer["forwarding_rules"], "#{prefix}.forwarding_rules"))
            end
          else
            errors.concat(validate_v2_load_balancer_protocol(load_balancer["protocol"], "#{prefix}.protocol"))
            errors << "#{prefix}.port is required" unless positive_integer?(load_balancer["port"])
            errors << "#{prefix}.target_port is required" unless positive_integer?(load_balancer["target_port"])
          end
          errors.concat(validate_v2_load_balancer_tls(load_balancer, prefix))
          errors.concat(validate_v2_dns_settings(load_balancer["dns"], "#{prefix}.dns"))

          errors
        end
      end

      def validate_v2_load_balancer_forwarding_rules(rules, prefix)
        rules.each_with_index.flat_map do |rule, index|
          rule_prefix = "#{prefix}[#{index}]"
          errors = []
          unless rule.is_a?(Hash)
            errors << "#{rule_prefix} must be a mapping"
            next errors
          end

          errors.concat(validate_v2_load_balancer_protocol(rule["entry_protocol"], "#{rule_prefix}.entry_protocol"))
          errors << "#{rule_prefix}.entry_port is required" unless positive_integer?(rule["entry_port"])
          errors.concat(validate_v2_load_balancer_protocol(rule["target_protocol"], "#{rule_prefix}.target_protocol"))
          errors << "#{rule_prefix}.target_port is required" unless positive_integer?(rule["target_port"])

          errors
        end
      end

      def validate_v2_load_balancer_protocol(protocol, prefix)
        return ["#{prefix} is required"] if blank?(protocol)
        return [] if %w[http https tcp udp].include?(protocol.to_s.downcase)

        ["#{prefix} must be one of: http, https, tcp, udp"]
      end

      def validate_v2_load_balancer_tls(load_balancer, prefix)
        tls = load_balancer["tls"]
        rules = load_balancer["forwarding_rules"]
        https = if rules.is_a?(Array) && !rules.empty?
                  rules.any? { |rule| rule.is_a?(Hash) && rule["entry_protocol"].to_s.downcase == "https" }
                else
                  load_balancer["protocol"].to_s.downcase == "https"
                end
        return ["#{prefix}.tls.certificate is required for HTTPS forwarding rules"] if tls.nil? && https
        return [] if tls.nil?
        return ["#{prefix}.tls must be a mapping"] unless tls.is_a?(Hash)

        certificate = tls["certificate"]
        return ["#{prefix}.tls.certificate is required for HTTPS forwarding rules"] if certificate.nil? && https
        return ["#{prefix}.tls.certificate must be a mapping"] unless certificate.is_a?(Hash)

        mode = certificate["mode"]
        errors = []
        errors << "#{prefix}.tls.certificate.mode must be one of: managed, existing" unless %w[managed existing].include?(mode)
        errors << "#{prefix}.tls.certificate.name is required" if blank?(certificate["name"])
        if mode == "managed"
          domains = certificate["domains"]
          errors << "#{prefix}.tls.certificate.domains must be a non-empty array" unless domains.is_a?(Array) && domains.any? { |domain| !blank?(domain) }
        elsif certificate.key?("domains") && !certificate["domains"].is_a?(Array)
          errors << "#{prefix}.tls.certificate.domains must be an array"
        end

        errors
      end
    end
  end
end
