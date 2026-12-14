# frozen_string_literal: true

module OPSd
  class CLI
    module Mutations
      TARGETS = {
        "add" => ManifestEditor::SECTIONS.keys,
        "remove" => ManifestEditor::SECTIONS.keys,
        "resize" => %w[compute-group database cache],
        "scale" => %w[compute-group],
        "attach" => %w[compute-group],
        "detach" => %w[compute-group]
      }.freeze

      private

      def run_mutation(command)
        target = @argv.shift
        return puts(mutation_usage(command)) if target.nil? || target == "help" || help_flag?(target)
        raise "Unsupported #{command} target: #{target}" unless TARGETS.fetch(command).include?(target)

        if command == "add"
          type = @argv.shift if %w[database cache node].include?(target)
          path = @argv.shift
          return puts(add_usage) if path.nil? || help_requested?(type, path)

          return add_resource(target, path, type)
        end

        path, id = @argv.shift(2)
        return puts(mutation_usage(command)) if path.nil? || id.nil? || help_requested?(path, id)

        case command
        when "remove"
          edit_manifest(path, "Removed #{resource_label(target)}: #{id}") { |editor| editor.remove(target, id) }
        when "resize"
          profile = required_option(command, target, "--profile", "<profile>")
          edit_manifest(path, "Resized #{target.tr('-', ' ')}: #{id} -> #{profile}") do |editor|
            editor.resize(target, id, profile)
          end
        when "scale"
          replicas = required_option(command, target, "--replicas", "<count>")
          raise "--replicas must be at least 1" if replicas < 1

          edit_manifest(path, "Scaled compute group: #{id} -> #{replicas} replicas") do |editor|
            editor.scale(id, replicas)
          end
        when "attach"
          balancer = required_option(command, target, "--to", "<load-balancer-id>")
          edit_manifest(path, "Attached compute group: #{id} -> #{balancer}") { |editor| editor.attach(id, balancer) }
        when "detach"
          balancer = required_option(command, target, "--from", "<load-balancer-id>")
          edit_manifest(path, "Detached compute group: #{id} -/-> #{balancer}") { |editor| editor.detach(id, balancer) }
        end
      end

      def resource_label(target)
        target == "cdn-endpoint" ? "CDN endpoint" : target.tr("-", " ")
      end

      def mutation_usage(command)
        case command
        when "add" then add_usage
        when "remove" then remove_usage
        when "resize" then resize_usage
        when "scale" then scale_usage
        when "attach" then attach_usage
        when "detach" then detach_usage
        end
      end

      def required_option(command, target, flag, placeholder)
        value = nil
        until @argv.empty?
          token = @argv.shift
          raise "Unknown #{command} #{target} option: #{token}" unless token == flag

          value = option_value(token)
          value = Integer(value, 10) if flag == "--replicas"
        end
        raise "Usage: opsd #{command} #{target} <manifest.yaml> <#{target}-id> #{flag} #{placeholder}" if value.nil?

        value
      rescue ArgumentError
        raise "--replicas must be an integer"
      end

      def option_value(flag)
        value = @argv.shift
        raise "Missing value for #{flag}" if value.nil? || value.empty?

        value
      end

      def add_options(target, flags, options = {})
        until @argv.empty?
          flag = @argv.shift
          raise "Unknown add #{target} option: #{flag}" unless flags.include?(flag)

          value = option_value(flag)
          key = flag.delete_prefix("--").tr("-", "_")
          case flag
          when "--port", "--target-port", "--replicas"
            options[key] = Integer(value, 10)
          when "--attach-to", "--link"
            values = options.fetch(flag == "--link" ? "links" : "attach_to")
            values << value unless values.include?(value)
          else
            options[key] = value
          end
        end
        options
      rescue ArgumentError
        raise "Invalid integer for #{flag}: #{value}"
      end

      def add_resource(target, path, type)
        case target
        when "database", "cache"
          default_id = target == "database" ? "db-main" : "cache-main"
          options = add_options(target, %w[--id], "id" => default_id)
          entry = options.merge("engine" => type, "profile" => "db-s-1vcpu-1gb")
          addon = detail = type
        when "object-storage"
          defaults = { "id" => "assets-main", "profile" => "standard", "visibility" => "private" }
          entry = add_options(target, %w[--id --visibility], defaults)
          addon = "spaces"
          detail = entry["visibility"]
        when "cdn-endpoint"
          entry = cdn_endpoint_options
          addon = "cdn"
          detail = entry["visibility"]
        when "node"
          entry = add_options(target, %w[--id --role --profile --image], "type" => type, "image" => "ubuntu-24-04")
          unless %w[id role profile].all? { |key| entry.key?(key) }
            raise "Usage: opsd add node <type> <manifest.yaml> --id <node-id> --role <role> --profile <profile> [--image <image>]"
          end
          addon = detail = type
        when "load-balancer"
          entry = add_options(target, %w[--id --visibility --protocol --port --target-port], "protocol" => "http")
          unless %w[id visibility port target_port].all? { |key| entry.key?(key) }
            raise "Usage: opsd add load-balancer <manifest.yaml> --id <load-balancer-id> --visibility <public|private> --port <port> --target-port <port> [--protocol <protocol>]"
          end
          addon = detail = entry["visibility"]
        when "compute-group"
          entry = compute_group_options
          detail = entry["role"]
        end

        edit_manifest(path, "Added #{resource_label(target)}: #{entry['id']} (#{detail})") do |editor, provider|
          ensure_provider_addon_supported!(provider, section_key: ManifestEditor::SECTIONS.fetch(target), value: addon) if addon
          editor.add(target, entry)
        end
      end

      def compute_group_options
        flags = %w[--id --role --type --profile --replicas --image --port --attach-to --link]
        entry = add_options("compute-group", flags, "replicas" => 1, "links" => [], "attach_to" => [])
        unless %w[id role type profile].all? { |key| entry.key?(key) }
          raise "Usage: opsd add compute-group <manifest.yaml> --id <compute-group-id> --role <role> --type <type> --profile <profile> [--replicas <count>] [--image <image>] [--port <port>] [--attach-to <load-balancer-id>] [--link <resource-id>]"
        end

        entry.delete("links") if entry["links"].empty?
        entry.delete("attach_to") if entry["attach_to"].empty?
        entry
      end

      def cdn_endpoint_options
        flags = %w[--id --origin --visibility --domain --record]
        options = add_options("cdn-endpoint", flags, "id" => "assets-cdn", "visibility" => "public")
        unless options.key?("origin")
          raise "Usage: opsd add cdn-endpoint <manifest.yaml> --origin <object-storage-id> [--id <cdn-endpoint-id>] [--visibility <public|private>] [--domain <domain>] [--record <record>]"
        end
        raise "Cannot use --record without --domain" if options.key?("record") && !options.key?("domain")

        entry = options.slice("id", "origin", "visibility")
        if options.key?("domain")
          entry["dns"] = { "enabled" => true, "domain" => options["domain"], "record" => options.fetch("record", "assets") }
        end
        entry
      end

      def edit_manifest(path, summary)
        manifest = load_manifest(path)
        manifest.validate!
        yield ManifestEditor.new(manifest), manifest.provider
        capability_validator_for(manifest.provider).validate!(manifest)
        manifest.validate!
        File.write(path, YAML.dump(manifest.data))

        puts "Updated manifest: #{path}"
        puts summary
        puts
        puts "Next steps:"
        puts "  opsd validate manifest #{path}"
        puts "  opsd render manifest #{path} --output <directory>"
      end

      def ensure_provider_addon_supported!(provider, section_key:, value:)
        supported_values = Array(provider_catalog_store.addons_catalog(provider)[section_key])
        return if supported_values.include?(value)

        supported_display = supported_values.empty? ? "none" : supported_values.join(', ')
        raise "Provider #{provider} does not support #{section_key}=#{value}. Supported values: #{supported_display}"
      end
    end
  end
end
