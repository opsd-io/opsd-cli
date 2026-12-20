# frozen_string_literal: true

require "minitest/autorun"

class SetupDocumentationTest < Minitest::Test
  def test_candidate_docs_keep_cli_and_provider_versions_separate
    install, quickstart, setup = %w[install quickstart setup].map do |name|
      File.read(path("docs/getting-started/#{name}.md"))
    end
    assert_includes install, "version=0.4.1"
    assert_includes quickstart, "Install CLI 0.4.1"
    assert_includes quickstart, "/docs/releases/0.4.1/doks-evaluation"
    assert_includes setup, "fresh shell with CLI 0.4.1"
    assert_includes quickstart, "cp demo.yaml two-nodes.yaml\nopsd scale compute-group two-nodes.yaml cluster --replicas 2"
    [File.read(path("README.md")), quickstart, setup].each do |guide|
      assert_includes guide, "export OPSD_MODULES_DIGITALOCEAN_REF=v0.3.0"
    end
  end

  def test_profile_is_created_in_the_workspace_used_for_the_first_render
    %w[README.md docs/getting-started/setup.md docs/getting-started/quickstart.md].each do |file|
      guide = File.read(path(file))
      commands = guide.scan(/^```bash\n(.*?)^```/m).flatten.join("\n")
      steps = ['export OPSD_WORKSPACE_ROOT="$(mktemp -d)"', 'cd "$OPSD_WORKSPACE_ROOT"',
               "opsd config profile create work", "opsd config profile use work", "opsd config profile current",
               "opsd init blueprint kubernetes-foundation demo.yaml --variant kubernetes",
               "opsd validate manifest demo.yaml", "opsd render manifest demo.yaml --output live"]
      indexes = steps.map { |step| commands.index(step) || flunk("#{file} is missing #{step}") }
      assert_equal indexes.sort, indexes, file
      assert_equal 1, commands.scan("export OPSD_WORKSPACE_ROOT=").size, file
      assert_match(/token\s+blank/i, guide, file)
    end
  end

  def test_platform_uses_a_separate_example_and_destination
    guide = File.read(path("docs/getting-started/setup.md"))
    assert_includes guide, "$OPSD_APP_ROOT/examples/kubernetes-environment.yaml"
    assert_includes guide, "kubernetes_version: 1.33.0-do.0"
    assert_match(/opsd modules sync platform-demo.yaml\nopsd render manifest platform-demo.yaml --output platform --include-platform/, guide)
    assert_includes guide, "platform/layers/00-bootstrap/argocd/root-application.yaml"
    assert_equal 1, guide.scan("--output live").size
  end

  def test_quickstart_hands_off_the_second_render_to_opentofu
    guide = File.read(path("docs/getting-started/quickstart.md"))
    assert_includes guide, "diff -u live/opsd.auto.tfvars two-nodes/opsd.auto.tfvars"
    assert_includes guide, "opsd export exit-pack two-nodes --output handoff.tar.gz"
    assert_match(%r{tar -xzf handoff.tar.gz.*cd "\$handoff/exit-pack".*tofu init -backend=false -input=false.*tofu validate}m, guide)
    refute_match(/^\s*(?:tofu (?:plan|apply)|opsd bootstrap)\b/, guide)
  end

  def test_platform_guides_distinguish_cached_schemas_from_skipped_resources
    setup = File.read(path("docs/getting-started/setup.md"))
    assert_includes setup, "## 4. Render the optional platform"
    assert_includes setup, "### Check offline validation coverage"
    %w[docs/getting-started/quickstart.md docs/reference/commands.md].each do |file|
      guide = File.read(path(file))
      assert_includes guide, "setup.md#4-render-the-optional-platform"
      assert_includes guide, "--platform --offline"
      assert_includes guide, "`Skipped`"
    end
    %w[platform-demo gateway-demo].each do |file|
      checks = setup.lines.grep(/^opsd validate manifest .*#{file}\.yaml/).map(&:strip)
      assert_equal 2, checks.size
      assert checks.first.end_with?(" --platform")
      assert checks.last.end_with?(" --platform --offline")
    end
    assert_includes setup, "gateway.networking.k8s.io/v1 Gateway"
    assert_includes setup, "116 valid and 9 skipped"
    assert_includes setup, "CLI 0.4.1 bundles this schema"
    refute_includes setup, "Public HTTPS is unsupported offline in CLI 0.3.0"
  end

  def test_main_entrypoints_link_to_the_canonical_setup_page
    assert_includes File.read(path("CONTRIBUTING.md")), "[Development Setup](./docs/getting-started/development-setup.md)"
    assert_includes File.read(path("README.md")), "[Setup](./docs/getting-started/setup.md)"
    assert_includes File.read(path("docs/index.md")), "[Setup](./getting-started/setup.md)"
    assert_includes File.read(path("docs/getting-started/install.md")), "[Setup](./setup.md)"
    assert_includes File.read(path("docs/getting-started/development-setup.md")), "[Setup](./setup.md)"
    assert_includes File.read(path("docs/getting-started/quickstart.md")), "[Setup](./setup.md)"
  end

  private

  def path(relative_path)
    File.expand_path("../#{relative_path}", __dir__)
  end
end
