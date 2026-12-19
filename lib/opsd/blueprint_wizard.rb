# frozen_string_literal: true

require_relative "wizard_catalog"

module OPSd
  class BlueprintWizard
    def run(manifest_data, variant)
      wizard_fields = Array(variant["wizard"].is_a?(Hash) ? variant["wizard"]["fields"] : nil)
      return manifest_data if wizard_fields.empty?

      ensure_interactive_wizard!

      answers = {}
      wizard_fields.each do |field_id|
        definition = WizardCatalog.field(field_id)
        next unless wizard_field_visible?(definition, answers, manifest_data)

        current_value = wizard_field_current_value(manifest_data, definition)
        current_value = nil unless wizard_field_current_value_usable?(current_value, definition)
        current_value = definition[:default] if current_value.nil? && definition.key?(:default)
        value = prompt_wizard_field(definition, current_value)
        next if value == :skip

        apply_wizard_value!(manifest_data, definition, value)
        answers[field_id] = value
      end

      manifest_data
    end

    private

    def ensure_interactive_wizard!
      return if $stdin.tty? && $stdout.tty?

      raise "Wizard mode requires an interactive terminal"
    end

    def wizard_field_visible?(definition, answers, manifest_data)
      conditions = definition[:when]
      return true unless conditions.is_a?(Hash)

      conditions.all? do |field_id, expected_value|
        current_value = answers.key?(field_id) ? answers[field_id] : wizard_field_current_value_by_id(manifest_data, field_id)
        current_value == expected_value
      end
    end

    def wizard_field_current_value(manifest_data, definition)
      targets = Array(definition[:targets])
      return nil if targets.empty?

      value_at_path(manifest_data, targets.first)
    end

    def wizard_field_current_value_by_id(manifest_data, field_id)
      definition = WizardCatalog.field(field_id)
      wizard_field_current_value(manifest_data, definition)
    end

    def wizard_field_current_value_usable?(value, definition)
      return false if value.nil?

      placeholders = Array(definition[:placeholder_values])
      return false if placeholders.include?(value)

      !(value.respond_to?(:empty?) && value.empty?)
    end

    def prompt_wizard_field(definition, current_value)
      label = definition.fetch(:label)
      description = definition[:description]
      type = definition.fetch(:type)

      case type
      when :enum
        prompt_enum_field(label, description, Array(definition[:choices]), current_value, definition)
      when :boolean
        prompt_boolean_field(label, description, current_value, definition)
      when :integer
        prompt_integer_field(label, description, current_value, definition)
      when :string, :secret
        prompt_string_field(label, description, current_value, definition)
      else
        raise "Unsupported wizard field type: #{type}"
      end
    end

    def prompt_enum_field(label, description, choices, current_value, definition)
      prompt_lines = [label]
      prompt_lines << description if description
      prompt_lines << "Options: #{choices.join(', ')}"
      prompt_lines << "Current: #{current_value}" if current_value

      value = prompt_with_text(prompt_lines.join("\n"), current_value, allow_blank: !definition.fetch(:required))
      return current_value if value.nil? && !definition.fetch(:required)
      validate_choice!(label, value, choices)
      value
    end

    def prompt_boolean_field(label, description, current_value, definition)
      prompt_lines = [label]
      prompt_lines << description if description
      prompt_lines << "Current: #{current_value ? 'yes' : 'no'}" unless current_value.nil?
      prompt_lines << "Answer y/n"

      value = prompt_with_text(prompt_lines.join("\n"), current_value, allow_blank: !definition.fetch(:required))
      return current_value if value.nil? && !definition.fetch(:required)
      return true if boolean_true?(value)
      return false if boolean_false?(value)

      raise "Invalid boolean for #{label}: #{value}"
    end

    def prompt_integer_field(label, description, current_value, definition)
      prompt_lines = [label]
      prompt_lines << description if description
      prompt_lines << "Current: #{current_value}" if current_value
      prompt_lines << "Min: #{definition[:min]}" if definition[:min]
      prompt_lines << "Max: #{definition[:max]}" if definition[:max]

      value = prompt_with_text(prompt_lines.join("\n"), current_value, allow_blank: !definition.fetch(:required))
      return current_value if value.nil? && !definition.fetch(:required)

      integer = Integer(value.to_s, 10)
      if definition[:min].is_a?(Integer) && integer < definition[:min]
        raise "Value for #{label} must be at least #{definition[:min]}"
      end
      if definition[:max].is_a?(Integer) && integer > definition[:max]
        raise "Value for #{label} must be at most #{definition[:max]}"
      end

      integer
    rescue ArgumentError
      raise "Invalid integer for #{label}: #{value}"
    end

    def prompt_string_field(label, description, current_value, definition)
      prompt_lines = [label]
      prompt_lines << description if description
      prompt_lines << "Current: #{current_value}" if current_value

      value = prompt_with_text(prompt_lines.join("\n"), current_value, allow_blank: !definition.fetch(:required))
      return current_value if value.nil? && !definition.fetch(:required)
      raise "Value for #{label} is required" if definition.fetch(:required) && (value.nil? || value.strip.empty?)

      value
    end

    def prompt_with_text(text, default, allow_blank:)
      print "#{text}\n> "
      response = $stdin.gets
      raise "Wizard cancelled: input closed." if response.nil?

      value = response.strip
      return default if value.empty? && !default.nil?
      return nil if value.empty? && allow_blank

      value
    end

    def validate_choice!(label, value, choices)
      return if choices.include?(value)

      raise "Invalid choice for #{label}: #{value}. Allowed values: #{choices.join(', ')}"
    end

    def boolean_true?(value)
      %w[y yes true 1].include?(value.to_s.downcase)
    end

    def boolean_false?(value)
      %w[n no false 0].include?(value.to_s.downcase)
    end

    def apply_wizard_value!(manifest_data, definition, value)
      Array(definition[:targets]).each do |path|
        set_value_at_path!(manifest_data, path, value)
      end
    end

    def value_at_path(data, path)
      keys = Array(path)
      return data if keys.empty?

      head, *tail = keys
      return nil unless data.is_a?(Hash) || data.is_a?(Array)

      next_value =
        if data.is_a?(Array)
          data[head.to_i]
        else
          data[head]
        end

      return next_value if tail.empty?

      value_at_path(next_value, tail)
    end

    def set_value_at_path!(data, path, value)
      keys = Array(path)
      raise "Cannot assign an empty path" if keys.empty?

      assign_path!(data, keys, value)
    end

    def assign_path!(container, keys, value)
      key, *remaining = keys

      if remaining.empty?
        if container.is_a?(Array)
          container[key.to_i] = value
        else
          container[key] = value
        end
        return
      end

      next_key = remaining.first

      if container.is_a?(Array)
        index = key.to_i
        container[index] ||= container_key_container(next_key)
        assign_path!(container[index], remaining, value)
      else
        container[key] ||= container_key_container(next_key)
        assign_path!(container[key], remaining, value)
      end
    end

    def container_key_container(next_key)
      next_key.to_s.match?(/\A\d+\z/) ? [] : {}
    end
  end
end
