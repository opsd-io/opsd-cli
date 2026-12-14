# frozen_string_literal: true

require "json"

module OPSd
  class Manifest
    # Interpreter for the keywords used in our bundled Environment schema.
    # No external schemas or user-supplied references are loaded.
    class Structure
      SCHEMA = JSON.parse(File.read(File.join(__dir__, "environment-v2alpha1.json")), freeze: true)
      TYPES = { "object" => Hash, "array" => Array, "boolean" => [TrueClass, FalseClass],
                "string" => String, "integer" => Integer, "number" => Numeric }.freeze
      NAMES = { "object" => "a mapping", "array" => "an array", "boolean" => "a boolean",
                "string" => "a string", "integer" => "a positive integer", "number" => "a positive number" }.freeze

      def errors(document)
        @errors = []
        check(document, SCHEMA, "")
        @errors
      end

      private

      def check(value, rule, path)
        if rule.key?("$ref")
          return check(value, SCHEMA.fetch("$defs").fetch(rule["$ref"].delete_prefix("#/$defs/")), path)
        end
        rule.fetch("allOf", []).each { |part| check(value, part, path) }
        if rule.key?("const") && value != rule["const"]
          @errors << "#{path} must be #{rule['const']}"
        end
        type = rule["type"]
        if type && !Array(TYPES.fetch(type)).any? { |klass| value.is_a?(klass) }
          @errors << (path.empty? ? "root document must be a YAML mapping" : "#{path} must be #{NAMES.fetch(type)}")
          return
        end

        case value
        when Hash
          check_object(value, rule, path)
        when Array
          return unless rule.key?("items")

          value.each_with_index { |item, index| check(item, rule["items"], "#{path}[#{index}]") }
        when String
          @errors << "#{path} must be a non-empty string" if rule["pattern"] && !value.match?(Regexp.new(rule["pattern"]))
        when Numeric
          if (rule["minimum"] && value < rule["minimum"]) || (rule["exclusiveMinimum"] && value <= rule["exclusiveMinimum"])
            @errors << "#{path} must be #{NAMES.fetch(type)}"
          end
        end
      end

      def check_object(value, rule, path)
        prefix = path.empty? ? "" : "#{path}."
        properties = rule.fetch("properties", {})
        rule.fetch("required", []).each do |key|
          next if value.key?(key)

          message = properties.dig(key, "type") == "array" ? "must be an array" : "is required"
          @errors << "#{prefix}#{key} #{message}"
        end
        value.each do |key, item|
          field = "#{prefix}#{key}"
          check(key, rule["propertyNames"], field) if rule["propertyNames"]
          child = properties.fetch(key, rule["additionalProperties"])
          @errors << "#{field} is not supported" if child == false
          check(item, child, field) if child
        end
        condition = rule["if"]
        return unless condition

        matches = condition.fetch("required", []).all? { |key| value.key?(key) } &&
                  condition.fetch("properties", {}).all? { |key, test| value[key] == test.fetch("const") }
        branch = rule[matches ? "then" : "else"]
        check(value, branch, path) if branch
      end
    end
  end
end
