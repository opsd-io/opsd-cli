# frozen_string_literal: true

require "minitest/autorun"
require "opsd/manifest"
require "opsd/manifest_yaml"

class ManifestDocumentationTest < Minitest::Test
  GUIDE = File.expand_path("../docs/manifest.md", __dir__)

  def test_yaml_examples_parse_and_complete_environments_validate
    examples = File.read(GUIDE).scan(/^```yaml\n(.*?)^```/m)
    concrete = 0
    examples.each_with_index do |(yaml), index|
      document = OPSd::ManifestYaml.load(yaml, "docs/manifest.md example #{index + 1}")
      next unless document.is_a?(Hash) && document["kind"] == "Environment"

      if document.dig("spec", "provider") == "<provider>"
        # Supply the two constrained values in the contract skeleton.
        document["spec"]["provider"] = "digitalocean"
        document.dig("spec", "origin", "modules")["commit"] = "a" * 40
      else
        concrete += 1
      end
      OPSd::Manifest.new(document).validate!
    rescue OPSd::Manifest::ValidationError => e
      flunk "docs/manifest.md example #{index + 1}: #{e.errors.join(', ')}"
    end
    assert_operator concrete, :>, 0, "Expected a complete Environment example"
  end
end
