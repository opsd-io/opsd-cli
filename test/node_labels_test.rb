# frozen_string_literal: true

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

  %w[terraform tofu].each do |tool|
    define_method("test_#{tool}_decodes_generated_node_labels") do
      installed = ENV.fetch("PATH").split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, tool)) }
      skip "#{tool} is not installed" unless installed

      # Isolate variable parsing from the provider, modules and backend.
      output = render("live")
      fixture = @root.join("variables")
      fixture.mkdir
      %w[variables.tf opsd.auto.tfvars].each { |name| FileUtils.cp(output.join(name), fixture) }
      env = { "CHECKPOINT_DISABLE" => "1", "TF_INPUT" => "0", "TF_CLI_ARGS" => nil, "TF_CLI_ARGS_console" => nil }
      stdout, stderr, status = Open3.capture3(env, tool, "-chdir=#{fixture}", "console", "-no-color",
                                             "-var=digitalocean_token=placeholder", chdir: ROOT,
                                             stdin_data: "jsonencode(var.node_labels)\n")
      assert status.success?, stderr
      # The console prints the JSON string as a quoted HCL string.
      assert_equal LABELS, JSON.parse(JSON.parse(stdout))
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
