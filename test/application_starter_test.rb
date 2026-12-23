# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "opsd/cli"
require "opsd/application_starter"

class ApplicationStarterTest < Minitest::Test
  def setup
    @root = Pathname(Dir.mktmpdir)
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def start(pattern, *options)
    path = @root.join(options.empty? ? pattern : "production")
    out, err = capture_io { OPSd::CLI.run(["init", "application", pattern, path.to_s, *options]) }
    assert_empty err
    assert_includes out, "opsd validate manifest environment.yaml"
    assert_includes path.join(".gitignore").read, "/.opsd/"
    refute_includes path.join(".gitignore").read, "opsd.lock.yaml"
    data = OPSd::ManifestYaml.load_file(path.join("environment.yaml"))
    manifest = OPSd::Manifest.new(data)
    manifest.validate!
    prerequisites = path.join("prerequisites.yaml")
    objects = prerequisites.file? ? YAML.load_stream(prerequisites.read) : []
    assert_empty objects.reject { |object| %w[Namespace PersistentVolumeClaim].include?(object["kind"]) }
    [manifest, data.dig("spec", "layers", "applications", "components", "web-app", "values", "workloads"), objects]
  end

  def test_stateless_patterns
    internal, web, objects = start("internal")
    assert_empty internal.databases
    assert_equal 8080, web.dig("web", "servicePort")
    assert_empty objects
    _, apps, objects = start("public")
    assert_equal "public", apps.dig("frontend", "gateway")
    refute apps.fetch("api").key?("gateway")
    assert_equal %w[demo monitoring], objects.map { |object| object.dig("metadata", "name") }
    catalog, api, = start("managed-database")
    assert_equal "postgres", catalog.databases.first.fetch("engine")
    assert_equal "catalog-db", api.dig("catalog", "env", "PGRST_DB_URI", "secretKeyRef", "name")
  end

  def test_db_placement_preserves_the_application_and_removes_only_the_local_database_claim
    development, local, dev_objects = start("stateful")
    production, remote, prod_objects = start("stateful", "--managed-database")
    assert_empty development.databases
    assert_equal "mysql", local.dig("shop", "env", "DB_SERVER")
    assert_equal %w[mysql shop], local.keys
    assert_equal ["shop"], remote.keys
    assert_equal local.dig("shop", "image"), remote.dig("shop", "image")
    assert_equal "mysql", production.databases.first["engine"]
    assert production.databases.first.dig("lifecycle", "prevent_destroy")
    assert_equal production.databases.first.dig("config", "database_name"), remote.dig("shop", "env", "DB_NAME")
    assert_equal "0", remote.dig("shop", "env", "PS_INSTALL_AUTO")
    %w[DB_SERVER DB_PORT DB_USER DB_PASSWD].each do |variable|
      assert_equal "shop-db", remote.dig("shop", "env", variable, "secretKeyRef", "name")
    end
    claims = lambda do |resources|
      resources.select { |obj| obj["kind"] == "PersistentVolumeClaim" }.map { |obj| obj["metadata"].values_at("namespace", "name") }
    end
    assert_equal [%w[demo shop-db], %w[demo shop-files]], claims.call(dev_objects)
    assert_equal [%w[shop shop-files]], claims.call(prod_objects)
  end

  def test_existing_paths_and_invalid_options_are_rejected
    marker = @root.join("environment.yaml")
    marker.write("unchanged")
    @root.join("link").make_symlink(@root)
    [["internal", @root], ["internal", @root.join("link")], ["../other", @root.join("new")],
     ["public", @root.join("new"), "--managed-database"], ["stateful", @root.join("new"), "--other"]].each do |args|
      capture_io do
        error = assert_raises(SystemExit) { OPSd::CLI.run(%w[init application] + args.map(&:to_s)) }
        assert_equal 1, error.status
      end
    end
    assert_equal "unchanged", marker.read
    refute @root.join("new").exist?
  end
end
