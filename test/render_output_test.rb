# frozen_string_literal: true

require "minitest/autorun"
require "opsd/renderer"

class RenderOutputTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def setup
    @manifest = OPSd::Manifest.new(YAML.load_file(File.join(ROOT, "examples/kubernetes-environment.yaml")))
    @renderer = OPSd::Renderer.new(app_root: ROOT, workspace_root: ROOT)
  end

  def test_template_layer_tfvars_and_platform_failures_are_retryable
    Dir.mktmpdir do |dir|
      output = Pathname(dir).join("rendered")
      fail_step = ->(*, **) { raise "late failure" }
      [:generate_scenario, :render_kubernetes_tfvars, :layer, :platform].each do |step|
        error = assert_raises(RuntimeError) do
          case step
          when :platform
            @renderer.render(@manifest, output) do |stage|
              assert stage.join("opsd.manifest.yaml").file?
              refute output.exist?
              fail_step.call
            end
          when :layer
            OPSd::KubernetesLayerRenderer.stub(:new, fail_step) { @renderer.render(@manifest, output) }
          else
            @renderer.stub(step, fail_step) { @renderer.render(@manifest, output) }
          end
        end
        assert_equal "late failure", error.message
        assert_empty Dir.children(dir)
      end
      @renderer.render(@manifest, output) { |stage| stage.join("platform.yaml").write("ok") }
      assert_equal "ok", output.join("platform.yaml").read
      refute_includes output.join("main.tf").read, ".opsd-render-"
    end
  end

  def test_one_inconsistent_generated_module_blocks_publication
    Dir.mktmpdir do |dir|
      output = Pathname(dir).join("rendered")
      pin = @manifest.origin.fetch("modules").merge("provider" => @manifest.provider)
      source = pin.transform_keys(&:to_sym)
      error = assert_raises(RuntimeError) do
        @renderer.render(@manifest, output, module_lock: { "provider_modules" => pin }, module_source: source) do |stage|
          main = stage.join("main.tf")
          assert_operator main.read.scan(pin.fetch("repo")).length, :>, 1
          main.write(main.read.sub(pin.fetch("repo"), "https://example.invalid/other.git"))
        end
      end
      assert_includes error.message, "main.tf"
      assert_empty Dir.children(dir)
    end
  end

  def test_never_replaces_an_existing_or_concurrently_created_destination
    Dir.mktmpdir do |dir|
      output = Pathname(dir).join("rendered")
      assert_raises(RuntimeError) { @renderer.render(@manifest, output) { output.mkdir } }
      assert_empty output.children
      output.rmdir
      output.make_symlink("missing")
      assert_raises(RuntimeError) { @renderer.render(@manifest, output) }
      assert output.symlink?
      output.unlink
      output.write("keep")
      assert_raises(RuntimeError) { @renderer.render(@manifest, output) }
      assert_equal "keep", output.read
      assert_equal ["rendered"], Dir.children(dir)
    end
  end
end
