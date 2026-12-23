# frozen_string_literal: true

module OPSd
  class CLI
    module Blueprints
      private

      def run_list
        topic = @argv.shift

        case topic
        when nil, "--help", "-h", "help"
          puts list_usage
        when "blueprints"
          raise "Unknown list blueprints option: #{@argv.first}" unless @argv.empty?
          print_blueprints
        else
          raise "Unsupported list topic: #{topic}"
        end
      end

      def run_describe
        subject = @argv.shift

        case subject
        when nil, "--help", "-h", "help"
          puts describe_usage
        when "blueprint"
          run_describe_blueprint
        else
          raise "Unsupported describe subject: #{subject}"
        end
      end

      def run_describe_blueprint
        blueprint_id = @argv.shift
        return puts(describe_usage) if blueprint_id.nil? || help_flag?(blueprint_id) || help_requested?

        variant_id = nil
        until @argv.empty?
          token = @argv.shift
          case token
          when "--variant"
            variant_id = @argv.shift
            raise "Missing value for --variant" if variant_id.nil? || variant_id.empty?
          else
            raise "Unknown describe blueprint option: #{token}"
          end
        end

        ensure_provider_supported_for_catalog!

        blueprint = template_store.blueprint(provider: effective_provider, id: blueprint_id)
        raise "Unsupported blueprint: #{blueprint_id}" if blueprint.nil?

        # A description requires valid provider profiles even when it only displays add-ons.
        provider_catalog_store.profile_catalog(effective_provider)
        print_blueprint_details(
          blueprint,
          requested_variant_id: variant_id,
          addons_catalog: provider_catalog_store.addons_catalog(effective_provider)
        )
      end

      def init_application
        return puts(init_usage) if @argv.empty? || help_requested?

        pattern, destination, *options = @argv
        managed = options == ["--managed-database"]
        unless destination && !destination.start_with?("-") && (options.empty? || (managed && pattern == "stateful"))
          raise init_usage
        end

        require_relative "../application_starter"
        project = ApplicationStarter.new(@app_root).create(pattern, destination, managed:)
        puts "Created #{project}/environment.yaml for local review."
        puts "Review prerequisites.yaml before deployment." if project.join("prerequisites.yaml").file?
        puts "Next steps:"
        puts "  cd #{Shellwords.escape(destination)}"
        puts '  export OPSD_WORKSPACE_ROOT="$PWD"'
        puts "  opsd config profile create preview"
        puts "  opsd config profile use preview"
        puts "  opsd validate manifest environment.yaml"
      end

      def run_init
        subcommand = @argv.shift

        case subcommand
        when nil, "--help", "-h", "help"
          puts init_usage
        when "application"
          init_application
        when "blueprint"
          init_blueprint
        else
          raise "Unsupported init target: #{subcommand}"
        end
      end

      def init_blueprint
        identifier = @argv.shift
        return puts(init_usage) if identifier.nil? || help_flag?(identifier) || help_requested?

        output, options = parse_init_options!(@argv)
        @catalog_resolution = module_catalog.resolve_for_init(effective_provider, output)
        ensure_provider_supported_for_catalog!
        blueprint = template_store.blueprint(provider: effective_provider, id: identifier)
        raise "Unsupported blueprint: #{identifier}" if blueprint.nil?

        variant = select_blueprint_variant(blueprint, requested_variant_id: options.fetch("variant", nil))
        default_output = "#{identifier}-#{variant.fetch('id')}.environment.yaml"

        output_path = Pathname(output || default_output)
        confirm_overwrite_file!(output_path) if output_path.exist?

        manifest_data = BlueprintManifest.new.build(
          blueprint, variant, provider: effective_provider, resolution: catalog_resolution,
          region: config_store.profile_value(selected_profile_name, "region")
        )
        manifest_data = BlueprintWizard.new.run(manifest_data, variant) if options["wizard"]
        Manifest.new(manifest_data).validate_blueprint_metadata!
        output_path.dirname.mkpath
        output_path.write(YAML.dump(manifest_data))

        puts "Created manifest: #{output_path}"
        puts
        puts "Next step:"
        puts "  opsd validate manifest #{output_path}"
      end

      def print_blueprints
        ensure_provider_supported_for_catalog!

        puts "Blueprint Catalog"
        puts "Provider: #{effective_provider}"
        puts
        entries = template_store.blueprint_entries(provider: effective_provider)

        entries.each_with_index do |blueprint, index|
          variant_ids = blueprint[:variants].map { |variant| variant.fetch("id") }
          puts "  #{blueprint[:id]}"
          puts "    title: #{blueprint[:title]}"
          puts "    description: #{blueprint[:description]}"
          puts "    variants: #{variant_ids.join(', ')}"
          puts unless index == entries.length - 1
        end

        puts
        puts "Next steps:"
        puts "  opsd describe blueprint <blueprint> [--variant <variant>]"
        puts "  opsd init blueprint <blueprint> [output.yaml] [--variant <variant>]"
      end

      def print_blueprint_details(blueprint, requested_variant_id:, addons_catalog:)
        puts "Blueprint: #{blueprint[:title]}"
        puts "ID: #{blueprint[:id]}"
        puts "Provider: #{blueprint[:provider]}"
        puts "Description: #{blueprint[:description]}" unless blueprint[:description].to_s.empty?
        usecases = Array(blueprint[:usecases])
        puts "Use cases: #{usecases.join(', ')}" unless usecases.empty?
        puts
        puts "Variants:"

        variants =
          if requested_variant_id
            selected = blueprint[:variants].find { |variant| variant.fetch("id") == requested_variant_id }
            raise "Unsupported variant #{requested_variant_id} for blueprint #{blueprint[:id]}" if selected.nil?

            [selected]
          else
            blueprint[:variants]
          end

        variants.each_with_index do |variant, index|
          puts "  #{variant.fetch('id')}"
          title = variant.fetch("title", "").to_s
          description = variant.fetch("description", "")
          merged_description = [title, description].reject(&:empty?).join(". ")
          puts "    description: #{merged_description}" unless merged_description.empty?
          components = Array(variant["components"])
          if components.length == 1
            puts "    component: #{components.first}"
          elsif components.any?
            puts "    components:"
            components.each { |component| puts "      - #{component}" }
          end

          if requested_variant_id
            changes = summarize_variant_in_place_changes(variant)
            unless changes.empty?
              puts "    allowed customizations:"
              changes.each { |line| puts "      - #{line}" }
            end

            addons = summarize_variant_optional_addons(variant, addons_catalog)
            unless addons.empty?
              puts "    optional add-ons:"
              addons.each { |line| puts "      - #{line}" }
            end
          end
          puts unless index == variants.length - 1
        end

        puts
        puts "Next step:"
        if requested_variant_id
          puts "  opsd init blueprint #{blueprint[:id]} [output.yaml] --variant #{requested_variant_id}"
        else
          puts "  opsd describe blueprint #{blueprint[:id]} [--variant <variant>]"
          puts "  opsd init blueprint #{blueprint[:id]} [output.yaml] [--variant <variant>]"
        end
      end

      def parse_init_options!(args)
        options = {}
        output = nil

        until args.empty?
          token = args.shift

          case token
          when "--variant"
            variant_id = args.shift
            raise "Missing value for --variant" if variant_id.nil? || variant_id.empty?

            options["variant"] = variant_id
          when "--wizard"
            options["wizard"] = true
          when /\A--/
            raise "Unknown init option: #{token}"
          else
            raise "Unexpected extra argument: #{token}" unless output.nil?

            output = token
          end
        end

        [output, options]
      end

      def confirm_overwrite_file!(path)
        unless $stdin.tty? && $stdout.tty?
          raise "Refusing to overwrite existing file: #{path}"
        end

        print "File #{path} already exists. Overwrite? [y/N] "
        answer = $stdin.gets.to_s.strip.downcase
        puts
        raise "Refusing to overwrite existing file: #{path}" unless %w[y yes].include?(answer)
      end

      def select_blueprint_variant(blueprint, requested_variant_id: nil)
        variants = blueprint[:variants]
        raise "Blueprint #{blueprint[:id]} has no variants" if variants.empty?

        if requested_variant_id
          variant = variants.find { |entry| entry.fetch("id") == requested_variant_id }
          raise "Unsupported variant #{requested_variant_id} for blueprint #{blueprint[:id]}" if variant.nil?

          return variant
        end

        return variants.first if variants.length == 1

        available = variants.map { |variant| variant.fetch("id") }.join(", ")
        raise "Blueprint #{blueprint[:id]} requires --variant. Available variants: #{available}"
      end

      def summarize_variant_in_place_changes(variant)
        capabilities = variant["capabilities"]
        return [] unless capabilities.is_a?(Hash)

        editable = capabilities["editable"]
        return [] unless editable.is_a?(Hash)

        summary = []
        summary << "resize compute size" if Array(editable.dig("compute_groups", "allowed_profiles")).size > 1
        summary << "scale primary workload replicas" if editable.dig("compute_groups", "scale") == true
        summary << "resize database size" if editable.dig("databases", "allowed_profiles").is_a?(Array)
        summary << "resize cache size" if editable.dig("caches", "allowed_profiles").is_a?(Array)
        summary << "remove cache" if editable.dig("caches", "remove") == true
        summary << "remove load balancer" if editable.dig("load_balancers", "remove") == true
        summary.uniq
      end

      def summarize_variant_optional_addons(variant, addons_catalog)
        return [] unless addons_catalog.is_a?(Hash)

        editable = variant.dig("capabilities", "editable")
        return [] unless editable.is_a?(Hash)

        lines = []
        lines.concat(describe_engine_addons(editable["databases"], "database")) if editable["databases"].is_a?(Hash) && editable["databases"]["add"] == true
        lines.concat(describe_engine_addons(editable["caches"], "cache")) if editable["caches"].is_a?(Hash) && editable["caches"]["add"] == true
        if editable.dig("object_storage", "add") == true && Array(addons_catalog["object_storage"]).include?("spaces")
          lines << "add object storage"
        end
        if editable.dig("cdn_endpoints", "add") == true && Array(addons_catalog["cdn_endpoints"]).include?("cdn")
          lines << "add CDN endpoint"
        end
        if editable.dig("load_balancers", "add") == true
          visibility = Array(addons_catalog["load_balancers"])
          lines << "add #{visibility.join(' or ')} load balancer" unless visibility.empty?
        end
        if editable.dig("nodes", "add") == true
          lines << "add singleton VM node"
        end
        lines.uniq
      end

      def describe_engine_addons(rules, label)
        return [] unless rules.is_a?(Hash)

        Array(rules["allowed_engines"]).map do |engine|
          "add #{engine} #{label}"
        end
      end
    end
  end
end
