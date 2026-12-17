# frozen_string_literal: true

require "minitest/autorun"
require "opsd/manifest_yaml"

class ManifestYamlTest < Minitest::Test
  def test_keys_are_scoped_to_their_mapping_and_block_text_is_not_a_document
    yaml = "data: |\n  ---\n  key: value\nitems: [{id: first}, {id: second}]\n"
    data = OPSd::ManifestYaml.load(yaml, "valid.yaml")
    assert_equal "---\nkey: value\n", data.fetch("data")
    assert_equal %w[first second], data.fetch("items").map { |item| item.fetch("id") }
  end

  def test_identifies_both_lines_of_an_equivalent_key_without_printing_values
    error = assert_raises(RuntimeError) do
      OPSd::ManifestYaml.load("items:\n- name: first\n  \"n\\u0061me\": second\n", "demo.yaml")
    end
    assert_includes error.message, "demo.yaml: duplicate key at line 3 (first at line 2)"
    refute_includes error.message, "second"
  end

  def test_rejects_empty_stream_trailing_document_and_mapping_merges
    ["# no document", "id: x\n---\n", "id: x\n<<: {id: y}", "id: x\n'<<': {id: y}"].each do |yaml|
      assert_raises(RuntimeError) { OPSd::ManifestYaml.load(yaml, "demo.yaml") }
    end
  end

  def test_restricted_loading_disallows_aliases_and_ruby_objects
    ["a: &source value\nb: *source", "a: !ruby/object:Object {}"].each do |yaml|
      assert_raises(Psych::Exception) { OPSd::ManifestYaml.load(yaml, "demo.yaml") }
    end
  end
end
