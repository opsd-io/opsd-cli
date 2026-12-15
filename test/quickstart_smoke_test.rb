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

  def test_incomplete_render_fails_even_when_the_worker_count_is_correct
    @journey.send(:check_render, @live, 1)
    @live.join("outputs.tf").write("")
    error = assert_raises(RuntimeError) { @journey.send(:check_render, @live, 1) }
    assert_includes error.message, "live/outputs.tf"

    @live.join("variables.tf").delete
    error = assert_raises(RuntimeError) { @journey.send(:check_render, @live, 1) }
    assert_includes error.message, "live/variables.tf"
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
end
