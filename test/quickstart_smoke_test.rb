# frozen_string_literal: true

require "minitest/autorun"
require_relative "../scripts/ci/quickstart_smoke"

class QuickstartSmokeTest < Minitest::Test
  def setup
    @home = Pathname(Dir.mktmpdir)
    @journey = PublishedJourney.new(@home)
    @live = @home.join("live")
    @live.mkdir
    @live.join("main.tf").write(%w[project vpc kubernetes].map { |name| %Q[module "#{name}" {}] }.join("\n"))
    @live.join("variables.tf").write('variable "node_count" {}')
    @live.join("outputs.tf").write('output "workers" { value = var.node_count }')
    @live.join("opsd.auto.tfvars").write(<<~VARS)
      node_count = 1
      node_size = "s-2vcpu-4gb"
      node_auto_scale = false
    VARS
    @live.join("opsd.lock.yaml").write(YAML.dump(
      "opsd_cli" => { "version" => PublishedJourney::VERSION },
      "provider_modules" => { "version" => PublishedJourney::MODULE_TAG, "commit" => PublishedJourney::MODULE_SHA }
    ))
    @live.join("opsd.manifest.yaml").write(YAML.dump(
      "spec" => { "compute_groups" => [{ "id" => "cluster", "config" => { "node_count" => 1 } }] }
    ))
  end

  def teardown
    FileUtils.remove_entry(@home)
  end

  def test_checkout_examples_use_the_published_scale_command
    @journey.send(:check_examples)
    assert_includes PublishedJourney::PREVIEW, "opsd scale compute-group two-nodes.yaml cluster --replicas 2"
    assert_includes PublishedJourney::INSTALL, "version=0.5.0"
  end

  def test_stale_checkout_names_the_mismatched_guide
    copy_guides
    guide = @home.join("docs/tutorials/quickstart.md")
    guide.write(guide.read.sub("/releases/0.5.0/doks-evaluation", "/releases/0.4.1/doks-evaluation"))

    error = assert_raises(RuntimeError) { @journey.send(:check_examples, @home) }
    assert_includes error.message, "docs/tutorials/quickstart.md"
    assert_includes error.message, "/releases/0.5.0/doks-evaluation"
  end

  def test_archived_labels_do_not_relax_checkout_or_runtime_checks
    copy_guides
    @home.glob("**/*.md").each { |file| file.write(file.read.gsub("0.5.0", "0.4.1")) }
    @home.join("README.md").open("a") { |file| file.puts "These examples target CLI 0.4.1" }
    legacy = @home.join("docs/getting-started")
    legacy.mkpath
    FileUtils.cp(@home.join("docs/tutorials/install.md"), legacy)
    FileUtils.cp(@home.join("docs/how-to/setup.md"), legacy)
    commands = PublishedJourney::PREVIEW + PublishedJourney::HANDOFF
    intro = @home.join("docs/tutorials/quickstart.md").read.gsub(/^```bash.*?^```/m, "")
    legacy.join("quickstart.md").write("#{intro}\n```bash\n#{commands}```\n")
    pack = @home.join("docs/how-to/exit-pack.md").read.sub(/^```bash.*?^```/m, "")
    @home.join("docs/exit-pack.md").write(pack + @home.join("docs/how-to/validate-exit-pack.md").read)
    @journey.send(:check_examples, @home, bundled: true)
    error = assert_raises(RuntimeError) { @journey.send(:check_examples, @home) }
    assert_includes error.message, "docs/tutorials/install.md"

    lock = @live.join("opsd.lock.yaml")
    lock.write(lock.read.sub("0.5.0", "0.4.1"))
    assert_raises(RuntimeError) { @journey.send(:check_render, @live, 1) }
  end

  def test_scale_requires_matching_replica_and_node_counts_without_other_edits
    manifest = lambda do |replicas, nodes, name = "cluster"|
      group = { "id" => name, "replicas" => replicas, "config" => { "node_count" => nodes } }
      { "spec" => { "compute_groups" => [group] } }
    end
    original = manifest.call(1, 1)
    verify = ->(scaled) { @journey.send(:check_scaled_manifest, original, scaled) }
    verify.call(manifest.call(2, 2))
    assert_raises(RuntimeError) { verify.call(manifest.call(1, 2)) }
    assert_raises(RuntimeError) { verify.call(manifest.call(2, 1)) }
    assert_raises(RuntimeError) { verify.call(manifest.call(2, 2, "other")) }
    assert_equal manifest.call(1, 1), original
  end

  def test_post_init_report_accounts_for_real_module_links_and_rejects_other_changes
    link = @live.join(".terraform/modules/project/modules/protected-v1/kubernetes/main.tf")
    link.dirname.mkpath
    link.make_symlink("../../kubernetes/main.tf")
    report = <<~REPORT
      unmanaged ".terraform/modules/project/modules/protected-v1/kubernetes/main.tf"
      provider-lock ".terraform.lock.hcl"
      working ".terraform/"
    REPORT
    verify = ->(text) { @journey.send(:check_initialized_diff, @live, text) }
    verify.call(report)
    report.lines.each { |line| assert_raises(RuntimeError) { verify.call(report.sub(line, "")) } }
    assert_raises(RuntimeError) { verify.call(report + "modified \"main.tf\"\n") }
    link.unlink
    assert_raises(RuntimeError) { verify.call(report) }
  end

  def test_existing_service_directory_stops_before_running_commands
    @journey.instance_variable_set(:@workspace, @home)
    @home.join("without-valkey").mkdir
    error = assert_raises(RuntimeError) { @journey.send(:check_service, *PublishedJourney::SERVICES.last) }
    assert_includes error.message, "without-valkey"
  end

  def test_incomplete_render_fails_even_when_the_worker_count_is_correct
    @journey.send(:check_render, @live, 1)
    @live.join("outputs.tf").write("")
    error = assert_raises(RuntimeError) { @journey.send(:check_render, @live, 1) }
    assert_includes error.message, "live/outputs.tf"

    @live.join("variables.tf").delete
    error = assert_raises(RuntimeError) { @journey.send(:check_render, @live, 1) }
    assert_includes error.message, "live/variables.tf"
  end

  def test_exit_pack_identity_matches_manifest_bytes_and_allows_only_version_matched_legacy_metadata
    pack = @home.join("exit-pack")
    pack.mkdir
    manifest_bytes = YAML.dump({
      "metadata" => { "name" => "acme-prod", "environment" => "production", "region" => "fra1" }
    })
    pack.join("opsd.manifest.yaml").binwrite(manifest_bytes)
    metadata = {
      "opsd_version" => PublishedJourney::VERSION,
      "manifest" => {
        "name" => "acme-prod",
        "environment" => "production",
        "region" => "fra1",
        "sha256" => Digest::SHA256.hexdigest(manifest_bytes)
      }
    }

    @journey.send(:verify_exit_pack_identity, pack, metadata, version: PublishedJourney::VERSION)
    assert_raises(RuntimeError) do
      @journey.send(:verify_exit_pack_identity, pack, metadata.merge("manifest" => metadata.fetch("manifest").merge("name" => "other-prod")),
                    version: PublishedJourney::VERSION)
    end

    legacy = { "opsd_version" => PublishedJourney::VERSION, "manifest" => {} }
    @journey.send(:verify_exit_pack_identity, pack, legacy, version: PublishedJourney::VERSION)
    assert_raises(RuntimeError) do
      @journey.send(:verify_exit_pack_identity, pack, legacy, version: "0.5.1")
    end
    new_candidate = legacy.merge("opsd_version" => "0.5.1")
    assert_raises(RuntimeError) do
      @journey.send(:verify_exit_pack_identity, pack, new_candidate, version: "0.5.1")
    end
  end

  def test_stale_manifest_fails_even_when_the_variables_show_two_workers
    vars = @live.join("opsd.auto.tfvars")
    vars.write(vars.read.sub("node_count = 1", "node_count = 2"))
    error = assert_raises(RuntimeError) { @journey.send(:check_render, @live, 2) }
    assert_includes error.message, "live/opsd.manifest.yaml"
    assert_includes error.message, '["cluster", 1]'
  end

  def test_service_addition_must_change_only_main
    added = @home.join("with-postgres")
    FileUtils.cp_r(@live, added)
    check = -> { @journey.send(:check_delta, @live, added, %w[main.tf]) }
    assert_includes assert_raises(RuntimeError, &check).message, "got []"

    added.join("main.tf").open("a") { |file| file.puts 'module "postgres" {}' }
    check.call
    added.join("outputs.tf").write("unexpected change")
    error = assert_raises(RuntimeError, &check)
    assert_includes error.message, "with-postgres"
    assert_includes error.message, "outputs.tf"
  end

  def test_service_id_alone_does_not_prove_the_engine
    @live.join("opsd.manifest.yaml").write(YAML.dump(
      "spec" => { "databases" => [{ "id" => "primary-db", "engine" => "mysql" }] }
    ))
    error = assert_raises(RuntimeError) do
      @journey.send(:check_service_manifest, @live, "databases", [%w[primary-db postgres]])
    end
    assert_includes error.message, "postgres"
    assert_includes error.message, "mysql"
  end

  private

  def copy_guides
    %w[README.md CONTRIBUTING.md docs/tutorials/install.md docs/tutorials/quickstart.md
       docs/how-to/setup.md docs/release/packaging.md docs/reference/commands.md
       docs/how-to/exit-pack.md docs/how-to/scale-workers.md docs/how-to/validate-exit-pack.md].each do |file|
      target = @home.join(file)
      target.dirname.mkpath
      FileUtils.cp(PublishedJourney::ROOT.join(file), target)
    end
  end
end
