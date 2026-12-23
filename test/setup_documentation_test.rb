# frozen_string_literal: true

require "minitest/autorun"
require_relative "../scripts/ci/quickstart_smoke"
require_relative "../scripts/release/version_guides"

class SetupDocumentationTest < Minitest::Test
  def test_candidate_docs_keep_cli_and_provider_versions_separate
    install, quickstart, setup = %w[tutorials/install tutorials/quickstart how-to/setup].map do |name|
      File.read(path("docs/#{name}.md"))
    end
    assert_includes install, "version=#{PublishedJourney::VERSION}"
    assert_includes quickstart, "Install CLI #{PublishedJourney::VERSION}"
    assert_includes quickstart, "/docs/releases/#{PublishedJourney::VERSION}/doks-evaluation"
    assert_includes setup, "fresh shell with CLI #{PublishedJourney::VERSION}"
    assert_includes File.read(path("docs/how-to/scale-workers.md")), "cp demo.yaml two-nodes.yaml\nopsd scale compute-group two-nodes.yaml cluster --replicas 2"
    [File.read(path("README.md")), quickstart, setup].each do |guide|
      assert_includes guide, "export OPSD_MODULES_DIGITALOCEAN_REF=v0.3.0"
    end
  end

  def test_release_guides_select_the_candidate_without_modifying_history
    Dir.mktmpdir do |directory|
      root = Pathname(directory)
      version = "8.7.6"
      %w[docs README.md CONTRIBUTING.md].each { |name| FileUtils.cp_r(path(name), root) }
      readme = root.join("README.md")
      coverage = /<!-- cli-coverage:start -->.*?<!-- cli-coverage:end -->/m
      original_coverage = readme.read[coverage]
      refute_nil original_coverage
      ReleaseGuides.render(root, version)
      PublishedJourney.new(root).send(:check_examples, root, version:)
      assert_equal original_coverage, readme.read[coverage]
      assert_includes readme.read, "/docs/releases/#{version}/quickstart"
      assert_includes readme.read, "/docs/releases/0.5.0/installation"
      assert_includes root.join("docs/how-to/setup.md").read, "CLI 0.4.1 saved"
      assert_includes root.join("docs/release/process.md").read, "/docs/releases/#{version}/setup"
      assert_includes root.join("docs/release/process.md").read, "published 0.5.0 archives"
    end
  end

  def test_docs_snapshot_selects_the_same_release
    Dir.mktmpdir do |directory|
      version = "8.7.6"
      env = { "OPSD_RELEASE_VERSION" => version, "OUTPUT_DIR" => directory, "RUBY_BIN" => RbConfig.ruby }
      output, status = Open3.capture2e(env, "sh", path("scripts/release/build_docs_snapshot.sh"))
      assert status.success?, output
      snapshot = Pathname(directory).join("opsd_#{version}_docs")
      assert_includes snapshot.join("docs/tutorials/install.md").read, "version=#{version}\n"
      catalog = JSON.parse(snapshot.join("docs/website.json").read)
      catalog.fetch("applicationDiagrams").each do |diagram|
        diagram.fetch("variants").each do |variant|
          manifest = "examples/applications/#{variant.fetch('file')}.yaml"
          assert_equal File.read(path(manifest)), snapshot.join(manifest).read
        end
      end
      pages = catalog.fetch("pages")
      assert_equal pages.size, pages.map { |page| page.fetch("slug") }.uniq.size
      pages.each do |page|
        file = snapshot.join("docs", page.fetch("source"))
        assert_predicate file, :file?
        assert_match(/\A# .+/, file.read)
      end
      assert_predicate snapshot.join("lib/opsd/commands.rb"), :file?
      refute_predicate snapshot.join("docs/internal"), :exist?
      assert_includes snapshot.join("docs/release/packaging.md").read, "asdf install opsd #{version}"
    end
  end

  def test_mcp_setup_matches_the_shipped_example
    example = YAML.safe_load_file(path("examples/kubernetes-environment.yaml"))
    version = example.dig("spec", "origin", "modules", "version")
    %w[docs/how-to/mcp-setup.md docs/reference/mcp-hosts.md].each do |file|
      guide = File.read(path(file))
      assert_includes guide, "export OPSD_MODULES_DIGITALOCEAN_REF=#{version}\n"
      refute_includes guide, "/main/scripts/install.sh"
    end
  end

  def test_profile_is_created_in_the_workspace_used_for_the_first_render
    %w[README.md docs/how-to/setup.md docs/tutorials/quickstart.md].each do |file|
      guide = File.read(path(file))
      commands = guide.scan(/^```bash\n(.*?)^```/m).flatten.join("\n")
      steps = ['export OPSD_WORKSPACE_ROOT="$(mktemp -d)"', 'cd "$OPSD_WORKSPACE_ROOT"',
               "opsd config profile create work", "opsd config profile use work", "opsd config profile current",
               "opsd init blueprint kubernetes-foundation demo.yaml --variant kubernetes",
               "opsd validate manifest demo.yaml", "opsd render manifest demo.yaml --output live"]
      indexes = steps.map { |step| commands.index(step) || flunk("#{file} is missing #{step}") }
      assert_equal indexes.sort, indexes, file
      assert_equal 1, commands.scan("export OPSD_WORKSPACE_ROOT=").size, file
      assert_includes guide, "only for the provider and region", file
      refute_match(/token\s+blank/i, guide, file)
    end
  end

  def test_platform_uses_a_separate_example_and_destination
    guide = File.read(path("docs/how-to/setup.md"))
    assert_includes guide, "$OPSD_APP_ROOT/examples/kubernetes-environment.yaml"
    assert_includes guide, "kubernetes_version: 1.33.0-do.0"
    assert_match(/opsd modules sync platform-demo.yaml\nopsd render manifest platform-demo.yaml --output platform --include-platform/, guide)
    assert_includes guide, "platform/layers/00-bootstrap/argocd/root-application.yaml"
    assert_equal 1, guide.scan("--output live").size
  end

  def test_tutorial_ends_at_the_first_render_and_links_to_independent_tasks
    tutorial = File.read(path("docs/tutorials/quickstart.md"))
    refute_match(/^opsd (scale|export|add) |^  tofu /, tutorial)
    guide = %w[scale-workers exit-pack validate-exit-pack].map do |slug|
      assert_includes tutorial, "../how-to/#{slug}.md"
      File.read(path("docs/how-to/#{slug}.md"))
    end.join("\n")
    assert_includes guide, "diff -u live/opsd.auto.tfvars two-nodes/opsd.auto.tfvars"
    assert_includes guide, "opsd export exit-pack two-nodes --output handoff.tar.gz"
    assert_match(%r{tar -xzf handoff.tar.gz.*cd "\$handoff/exit-pack".*tofu init -backend=false -input=false.*tofu validate}m, guide)
    refute_match(/^\s*(?:tofu (?:plan|apply)|opsd bootstrap)\b/, guide)
  end

  def test_platform_guides_distinguish_cached_schemas_from_skipped_resources
    setup = File.read(path("docs/how-to/setup.md"))
    assert_includes setup, "## 4. Render the optional platform"
    assert_includes setup, "### Check offline validation coverage"
    %w[docs/tutorials/quickstart.md docs/reference/commands.md].each do |file|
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
    assert_includes setup, "CLI #{PublishedJourney::VERSION} bundles this schema"
    refute_includes setup, "Public HTTPS is unsupported offline in CLI 0.3.0"
  end

  def test_main_entrypoints_link_to_the_canonical_setup_page
    assert_includes File.read(path("CONTRIBUTING.md")), "[Development Setup](./docs/contributing/development-setup.md)"
    assert_includes File.read(path("README.md")), "[Setup](./docs/how-to/setup.md)"
    assert_includes File.read(path("docs/index.md")), "[Setup](./how-to/setup.md)"
    assert_includes File.read(path("docs/tutorials/install.md")), "[Setup](../how-to/setup.md)"
    assert_includes File.read(path("docs/contributing/development-setup.md")), "[Setup](../how-to/setup.md)"
    assert_includes File.read(path("docs/tutorials/quickstart.md")), "[Setup](../how-to/setup.md#4-render-the-optional-platform)"
  end

  private

  def path(relative_path)
    File.expand_path("../#{relative_path}", __dir__)
  end
end
