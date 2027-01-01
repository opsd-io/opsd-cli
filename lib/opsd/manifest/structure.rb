# frozen_string_literal: true

require "json"

module OPSd
  class Manifest
    # Local schema subset shared by Environment documents and pinned Helm values.
    # Only references to definitions in the same schema are resolved.
    class Structure
      SCHEMA = JSON.parse(File.read(File.join(__dir__, "environment-v2alpha1.json")), freeze: true)
      TYPES = { "object" => Hash, "array" => Array, "boolean" => [TrueClass, FalseClass],
                "string" => String, "integer" => Integer, "number" => Numeric }.freeze
      NAMES = { "object" => "a mapping", "array" => "an array", "boolean" => "a boolean",
                "string" => "a string", "integer" => "an integer", "number" => "a number" }.freeze

      def initialize(schema: SCHEMA)
        @schema = schema
      end

      def errors(document, path: "")
        @errors = []
        check(document, @schema, path)
        @errors
      end

      private

      def check(value, rule, path)
        return if rule == true
        if rule == false
          @errors << "#{path} is not supported"
          return
        end

        check_composed_rules(value, rule, path)
        return unless check_type(value, rule, path)

        case value
        when Hash then check_object(value, rule, path)
        when Array then check_array(value, rule, path)
        when String then check_string(value, rule, path)
        when Numeric then check_number(value, rule, path)
        end
      end

      def check_composed_rules(value, rule, path)
        if rule.key?("$ref")
          check(value, @schema.fetch("$defs").fetch(rule["$ref"].delete_prefix("#/$defs/")), path)
        end
        rule.fetch("allOf", []).each { |part| check(value, part, path) }
        check_constant(value, rule, path)
        check_enum(value, rule, path)
        check_condition(value, rule, path) if rule.key?("if")
      end

      def check_constant(value, rule, path)
        return unless rule.key?("const") && value != rule["const"]

        expected = rule["const"]
        message = expected.is_a?(Hash) || expected.is_a?(Array) ? "#{path} must match the fixed module value" : "#{path} must be #{expected}"
        @errors << message
      end

      def check_enum(value, rule, path)
        return unless rule.key?("enum") && !rule["enum"].include?(value)

        @errors << "#{path} must be one of: #{rule['enum'].join(', ')}"
      end

      def check_type(value, rule, path)
        type = rule["type"]
        return true unless type
        return true if Array(TYPES.fetch(type)).any? { |klass| value.is_a?(klass) }

        expected = positive_constraint?(rule) ? "a positive #{type}" : NAMES.fetch(type)
        @errors << (path.empty? ? "root document must be a YAML mapping" : "#{path} must be #{expected}")
        false
      end

      def check_array(value, rule, path)
        @errors << "#{path} must have at least #{rule['minItems']} items" if rule["minItems"] && value.size < rule["minItems"]
        @errors << "#{path} must have at most #{rule['maxItems']} items" if rule["maxItems"] && value.size > rule["maxItems"]
        @errors << "#{path} must contain unique items" if rule["uniqueItems"] && value.uniq.size != value.size
        return unless rule.key?("items")

        value.each_with_index { |item, index| check(item, rule["items"], "#{path}[#{index}]") }
      end

      def check_string(value, rule, path)
        if rule["minLength"] && value.length < rule["minLength"]
          @errors << "#{path} must have at least #{rule['minLength']} characters"
        end
        return unless rule["pattern"] && !value.match?(Regexp.new(rule["pattern"], timeout: 0.1))

        @errors << (rule["pattern"] == '\S' ? "#{path} must be a non-empty string" : "#{path} must match #{rule['pattern']}")
      end

      def check_number(value, rule, path)
        @errors << "#{path} must be at most #{rule['maximum']}" if rule["maximum"] && value > rule["maximum"]
        return unless (rule["minimum"] && value < rule["minimum"]) || (rule["exclusiveMinimum"] && value <= rule["exclusiveMinimum"])

        @errors << "#{path} must be #{numeric_minimum_message(value, rule)}"
      end

      def numeric_minimum_message(value, rule)
        return "a positive #{rule['type']}" if positive_constraint?(rule)
        return "at least #{rule['minimum']}" if rule["minimum"] && value < rule["minimum"]

        "greater than #{rule['exclusiveMinimum']}"
      end

      def positive_constraint?(rule)
        (rule["type"] == "integer" && rule["minimum"] == 1) ||
          (%w[integer number].include?(rule["type"]) && rule["exclusiveMinimum"] == 0)
      end

      def check_object(value, rule, path)
        prefix = path.empty? ? "" : "#{path}."
        properties = rule.fetch("properties", {})
        rule.fetch("required", []).each do |key|
          next if value.key?(key)

          message = properties[key].is_a?(Hash) && properties[key]["type"] == "array" ? "must be an array" : "is required"
          @errors << "#{prefix}#{key} #{message}"
        end
        value.each do |key, item|
          field = "#{prefix}#{key}"
          check(key, rule["propertyNames"], field) if rule["propertyNames"]
          child = properties.fetch(key, rule["additionalProperties"])
          check(item, child, field) unless child.nil?
        end
        rule.fetch("dependentSchemas", {}).each do |key, dependency|
          check(value, dependency, path) if value.key?(key)
        end
      end

      # Conditions are predicates. Only report findings in the selected branch.
      def check_condition(value, rule, path)
        start = @errors.size
        check(value, rule["if"], path)
        matches = @errors.slice!(start..).empty?
        branch = matches ? "then" : "else"
        check(value, rule[branch], path) if rule.key?(branch)
      end
    end
  end
end
