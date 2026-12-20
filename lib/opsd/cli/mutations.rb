# frozen_string_literal: true

require_relative "../manifest_update"

module OPSd
  class CLI
    module Mutations
      TARGETS = {
        "add" => Commands.subjects("add"),
        "remove" => ManifestEditor::SECTIONS.keys,
        "resize" => %w[compute-group database cache],
        "scale" => %w[compute-group],
        "attach" => %w[compute-group],
        "detach" => %w[compute-group]
      }.freeze

      UsageError = Class.new(StandardError)

      private

      def run_mutation(command)
        target = @argv.shift
        return puts(mutation_usage(command, target)) if target == "help" || help_requested?(target)
        raise mutation_usage(command) if target.nil?
        raise UsageError, "Unsupported #{command} target: #{target}" unless TARGETS.fetch(command).include?(target)

        return add_resource(target) if command == "add"

        path = mutation_argument("manifest_path")
        id = mutation_argument("resource_id")

        case command
        when "remove"
          raise UsageError, "Unexpected argument: #{@argv.first}" unless @argv.empty?

          edit_manifest(path, "Removed #{resource_label(target)}: #{id}") { |editor| editor.remove(target, id) }
        when "resize"
          profile = required_option(command, target, "--profile", "<profile>")
          edit_manifest(path, "Resized #{target.tr('-', ' ')}: #{id} -> #{profile}") do |editor|
            editor.resize(target, id, profile)
          end
        when "scale"
          replicas = required_option(command, target, "--replicas", "<count>")
          raise UsageError, "--replicas must be at least 1" if replicas < 1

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
      rescue UsageError => e
        raise "#{e.message}\n#{mutation_usage(command, target)}"
      end

      def mutation_argument(name)
        value = @argv.shift
        raise UsageError, "Expected #{name.tr('_', ' ')}" if value.to_s.empty? || value.start_with?("-")

        value
      end

      def resource_label(target)
        target == "cdn-endpoint" ? "CDN endpoint" : target.tr("-", " ")
      end

      def mutation_usage(command, target = nil)
        case command
        when "add" then add_usage(target)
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
          raise UsageError, "Unknown #{command} #{target} option: #{token}" unless token == flag
          raise UsageError, "Duplicate option: #{flag}" unless value.nil?

          value = option_value(token)
          value = Integer(value, 10) if flag == "--replicas"
        end
        raise "Usage: opsd #{command} #{target} <manifest.yaml> <#{target}-id> #{flag} #{placeholder}" if value.nil?

        value
      rescue ArgumentError
        raise UsageError, "--replicas must be an integer"
      end

      def option_value(flag)
        value = @argv.shift
        raise UsageError, "Missing value for #{flag}" if value.to_s.empty? || value.match?(/\A-(?:-|[A-Za-z])/)

        value
      end

      def add_target_usage(target)
        arguments = Commands::DEFINITIONS.fetch("add #{target}").map do |flag, argument|
          name = argument.fetch("name")
          label = name == "manifest_path" ? "<manifest.yaml>" : "<#{name}>"
          syntax = [flag, label].compact.join(" ")
          argument.fetch("required") ? syntax : "[#{syntax}]"
        end
        "Usage: opsd add #{target} #{arguments.join(' ')}"
      end

      def add_arguments(target)
        positionals, options = Commands::DEFINITIONS.fetch("add #{target}").partition { |flag, _| flag.nil? }
        names = positionals.map { |_, argument| argument.fetch("name") }
        arguments = names.to_h { |name| [name, mutation_argument(names.join(" followed by "))] }

        flags = options.to_h
        until @argv.empty?
          flag = @argv.shift
          argument = flags.fetch(flag) { raise UsageError, "Unknown add #{target} option: #{flag}" }
          key = argument.fetch("name")
          raise UsageError, "Duplicate option: #{flag}" if arguments.key?(key) && argument["type"] != "array"

          value = option_value(flag)
          case argument["type"]
          when "integer"
            arguments[key] = Integer(value, 10)
          when "array"
            values = arguments[key] ||= []
            values << value unless values.include?(value)
          else
            arguments[key] = value
          end
        end
        flags.each do |flag, argument|
          raise UsageError, "Missing #{flag}" if argument["required"] && !arguments.key?(argument.fetch("name"))
        end
        arguments
      rescue ArgumentError
        raise UsageError, "Invalid integer for #{flag}: #{value}"
      end

      def add_resource(target)
        entry = add_arguments(target)
        path = entry.delete("manifest_path")

        case target
        when "database", "cache"
          entry["id"] ||= target == "database" ? "db-main" : "cache-main"
          entry["profile"] = "db-s-1vcpu-1gb"
          addon = detail = entry["engine"]
        when "object-storage"
          entry["id"] ||= "assets-main"
          entry["profile"] = "standard"
          entry["visibility"] ||= "private"
          addon = "spaces"
          detail = entry["visibility"]
        when "cdn-endpoint"
          raise UsageError, "Cannot use --record without --domain" if entry.key?("record") && !entry.key?("domain")

          entry["id"] ||= "assets-cdn"
          entry["visibility"] ||= "public"
          if entry.key?("domain")
            entry["dns"] = { "enabled" => true, "domain" => entry.delete("domain"), "record" => entry.delete("record") || "assets" }
          end
          addon = "cdn"
          detail = entry["visibility"]
        when "node"
          entry["image"] ||= "ubuntu-24-04"
          addon = detail = entry["type"]
        when "load-balancer"
          entry["protocol"] ||= "http"
          addon = detail = entry["visibility"]
        when "compute-group"
          entry["replicas"] ||= 1
          detail = entry["role"]
        end

        edit_manifest(path, "Added #{resource_label(target)}: #{entry['id']} (#{detail})") do |editor, resolution|
          ensure_provider_addon_supported!(resolution, section_key: ManifestEditor::SECTIONS.fetch(target), value: addon) if addon
          editor.add(target, entry)
        end
      end

      def edit_manifest(path, summary)
        update = ManifestUpdate.new(path)
        manifest, resolution = manifest_operations.load_with_modules(path, source: update.source)
        manifest.validate!
        yield ManifestEditor.new(manifest), resolution
        manifest_operations.validate_capabilities!(manifest, resolution)
        manifest.validate!
        update.publish(YAML.dump(manifest.data))

        puts "Updated manifest: #{path}"
        puts summary
        puts
        puts "Next steps:"
        puts "  opsd validate manifest #{path}"
        puts "  opsd render manifest #{path} --output <directory>"
      end

      def ensure_provider_addon_supported!(resolution, section_key:, value:)
        provider = resolution.fetch(:provider)
        supported_values = Array(manifest_operations.provider_store(resolution).addons_catalog(provider)[section_key])
        return if supported_values.include?(value)

        supported_display = supported_values.empty? ? "none" : supported_values.join(', ')
        raise "Provider #{provider} does not support #{section_key}=#{value}. Supported values: #{supported_display}"
      end
    end
  end
end
