# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"
require "opsd/renderer"

class NodeLabelsTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  LABELS = { "team" => "dev", "example.com/team" => "platform", "app.kubernetes.io/part-of" => "api-v2",
             "pool.name" => "blue", "pool-name" => "001" }.freeze

  def setup
    @root = Pathname(Dir.mktmpdir("opsd-node-labels"))
    @data = YAML.safe_load_file(File.join(ROOT, "examples/kubernetes-environment.yaml"))
    @config = @data.dig("spec", "compute_groups", 0, "config")
    @config["node_labels"] = LABELS
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_explicit_and_inherited_labels_have_stable_quoted_keys
    first = render("first").join("opsd.auto.tfvars").read
    LABELS.each { |key, value| assert_includes first, %(  "#{key}" = "#{value}"\n) }
    assert_equal first, render("second").join("opsd.auto.tfvars").read
    @data["metadata"]["labels"] = @config.delete("node_labels")
    assert_equal first, render("inherited").join("opsd.auto.tfvars").read
    @config["node_labels"] = {}
    assert_match(/^node_labels\s+= \{\}$/, render("empty").join("opsd.auto.tfvars").read)
  end

  def test_hcl_template_markers_are_literal_in_map_strings
    @config["node_labels"] = { 'key${name}' => '%{value}' }
    vars = render("literal").join("opsd.auto.tfvars").read
    assert_includes vars, '"key$${name}" = "%%{value}"'
  end

  def add_databases
    @data["spec"]["databases"] = %w[postgres mysql].map do |engine|
      { "id" => engine, "engine" => engine, "profile" => "db-s-1vcpu-1gb",
        "config" => { "database_name" => 'data"set', "app_user_name" => '%{user}' } }
    end
  end

  def test_literal_strings_in_tfvars_and_database_modules
    @data["metadata"]["tags"] = ['owner:team-1', 'a${name}', '%{value}']
    add_databases
    output = render("literal")
    assert_includes output.join("opsd.auto.tfvars").read, '["owner:team-1", "a$${name}", "%%{value}", "kubernetes-basic"]'
    main = output.join("main.tf").read
    assert_equal 2, main.scan(/database_name\s+= "data\\"set"/).size
    assert_equal 2, main.scan(/app_user_name\s+= "%%\{user\}"/).size
  end

  %w[terraform tofu].each do |tool|
    define_method("test_#{tool}_decodes_generated_strings") do
      installed = ENV.fetch("PATH").split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, tool)) }
      skip "#{tool} is not installed" unless installed

      text = "Łódź \"blue\" \\path\n\t\r\b\f ${name} %{value} \\b"
      @config["node_labels"] = LABELS.merge('key${literal}' => text)
      @config["node_tags"] = ["team:blue", text]
      @data["metadata"]["tags"] = [text]
      add_databases
      output = render("live")
      _, error, result = Open3.capture3(tool, "fmt", "-write=false", "-no-color", output.to_s)
      assert result.success?, error

      # Isolate variable parsing from the provider, modules and backend.
      fixture = @root.join("variables")
      fixture.mkdir
      %w[variables.tf opsd.auto.tfvars].each { |name| FileUtils.cp(output.join(name), fixture) }
      env = { "CHECKPOINT_DISABLE" => "1", "TF_INPUT" => "0", "TF_CLI_ARGS" => nil, "TF_CLI_ARGS_console" => nil }
      expected = {
        "cluster_name" => "acme-cluster-prod", "project_name" => "acme-cluster-prod",
        "vpc_name" => "acme-cluster-prod-vpc", "vpc_description" => "OPSd kubernetes environment acme-cluster-prod VPC",
        "node_labels" => @config["node_labels"], "node_tags" => @config["node_tags"].sort,
        "cluster_tags" => [text, "kubernetes-basic"].sort
      }
      fields = expected.keys.map { |key| "#{key} = var.#{key}" }.join(", ")
      stdout, stderr, status = Open3.capture3(env, tool, "-chdir=#{fixture}", "console", "-no-color",
                                             "-var=digitalocean_token=placeholder", chdir: ROOT,
                                             stdin_data: "base64encode(jsonencode({#{fields}}))\n")
      assert status.success?, stderr
      # Base64 keeps the console from re-escaping template markers in its output.
      actual = JSON.parse(JSON.parse(stdout).unpack1("m0"))
      # Both tag variables are sets.
      %w[cluster_tags node_tags].each { |key| actual.fetch(key).sort! }
      assert_equal expected, actual
    end
  end

  private

  def render(name)
    path = @root.join(name)
    manifest = OPSd::Manifest.new(@data)
    manifest.validate!
    OPSd::Renderer.new(app_root: ROOT, workspace_root: ROOT).render(manifest, path)
    path
  end
end
