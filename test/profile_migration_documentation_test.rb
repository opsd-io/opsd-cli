# frozen_string_literal: true

require "minitest/autorun"

class ProfileMigrationDocumentationTest < Minitest::Test
  def test_profile_cleanup_is_visible_in_the_release_notes_and_guides
    notes = read("CHANGELOG.md").split(/^## \[0\.5\.0\]/).fetch(1).split(/^## /).first
    assert_includes notes, "Profiles now ask only for the provider and region"
    [notes, read("docs/getting-started/setup.md"), read("docs/reference/commands.md")].each do |text|
      assert_includes text, "opsd config profile remove-token work"
      assert_match(/revok/i, text)
    end
    setup = read("docs/getting-started/setup.md")
    assert_includes setup, "TF_VAR_digitalocean_token"
    assert_includes setup, "DIGITALOCEAN_TOKEN"
    assert_includes setup, "does not revoke the token"
  end

  def test_noninteractive_examples_require_an_independently_reviewed_context
    %w[docs/manifest.md docs/reference/commands.md].each do |guide|
      text = read(guide)
      assert_match(/^opsd bootstrap --context "\$\{EXPECTED_CONTEXT:\?[^}]+\}" --manifest \S+\.yaml$/, text)
      assert_match(/Enter\s+without a name to cancel/, text)
      refute_match(/EXPECTED_CONTEXT=.*kubectl config current-context/, text)
    end
  end

  private

  def read(relative_path)
    File.read(File.expand_path("../#{relative_path}", __dir__))
  end
end
