# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "rubygems/package"
require "tmpdir"
require "zlib"
require "minitest/autorun"
require "opsd/exit_pack_exporter"

class ExitPackExporterTest < Minitest::Test
  def test_export_is_deterministic_for_same_input
    Dir.mktmpdir("opsd-exit-pack") do |root|
      rendered_dir = File.join(root, "rendered")
      archive_one = File.join(root, "first.tar.gz")
      archive_two = File.join(root, "second.tar.gz")

      write_rendered_project(rendered_dir)

      exporter = OPSd::ExitPackExporter.new
      metadata_one = exporter.export(rendered_dir, archive_one)
      metadata_two = exporter.export(rendered_dir, archive_two)

      assert_equal File.binread(archive_one), File.binread(archive_two)
      assert_equal metadata_one, metadata_two

      entries = archive_entries(archive_one)
      assert_includes entries.keys, "exit-pack/opsd.exit-pack.json"
      assert_includes entries.keys, "exit-pack/HANDOFF.md"
      assert_includes entries.keys, "exit-pack/opsd.manifest.yaml"

      metadata = JSON.parse(entries.fetch("exit-pack/opsd.exit-pack.json"))
      assert_equal "opsd.exit-pack", metadata.fetch("format")
      assert_equal 1, metadata.fetch("format_version")
      assert_equal OPSd::VERSION, metadata.fetch("opsd_version")
      manifest_bytes = entries.fetch("exit-pack/opsd.manifest.yaml")
      assert_equal "demo", metadata.dig("manifest", "name")
      assert_equal "development", metadata.dig("manifest", "environment")
      assert_equal "fra1", metadata.dig("manifest", "region")
      assert_equal Digest::SHA256.hexdigest(manifest_bytes), metadata.dig("manifest", "sha256")
      handoff = entries.fetch("exit-pack/HANDOFF.md")
      assert_includes handoff, "### Confirm the Exit Pack identity"
      assert_includes handoff, "Name: demo"
      assert_includes handoff, "Manifest SHA-256: #{metadata.dig('manifest', 'sha256')}"
      assert_includes metadata.fetch("artifacts").map { |artifact| artifact.fetch("path") }, "opsd.lock.yaml"
      assert_includes metadata.fetch("artifacts").map { |artifact| artifact.fetch("path") }, "HANDOFF.md"
    end
  end

  def test_same_length_environment_names_have_distinct_identity_and_manifest_digests
    Dir.mktmpdir("opsd-exit-pack") do |root|
      first_render = File.join(root, "first-render")
      second_render = File.join(root, "second-render")
      write_rendered_project(first_render, name: "demo-prod")
      write_rendered_project(second_render, name: "test-prod")
      exporter = OPSd::ExitPackExporter.new

      first = exporter.export(first_render, File.join(root, "first.tar.gz"))
      second = exporter.export(second_render, File.join(root, "second.tar.gz"))

      assert_equal first.fetch("manifest").fetch("name").length, second.fetch("manifest").fetch("name").length
      assert_equal "demo-prod", first.dig("manifest", "name")
      assert_equal "test-prod", second.dig("manifest", "name")
      refute_equal first.dig("manifest", "sha256"), second.dig("manifest", "sha256")
      [
        [first, File.join(first_render, "opsd.manifest.yaml")],
        [second, File.join(second_render, "opsd.manifest.yaml")]
      ].each do |metadata, manifest_path|
        assert_equal Digest::SHA256.file(manifest_path).hexdigest, metadata.dig("manifest", "sha256")
      end
    end
  end

  def test_export_includes_required_rendered_artifacts
    Dir.mktmpdir("opsd-exit-pack") do |root|
      rendered_dir = File.join(root, "rendered")
      archive_path = File.join(root, "exit-pack.tar.gz")

      write_rendered_project(rendered_dir)

      exporter = OPSd::ExitPackExporter.new
      metadata = exporter.export(rendered_dir, archive_path)

      entries = archive_entries(archive_path)

      assert_includes entries.keys, "exit-pack/README.md"
      assert_includes entries.keys, "exit-pack/main.tf"
      assert_includes entries.keys, "exit-pack/opsd.auto.tfvars"
      assert_includes entries.keys, "exit-pack/opsd.lock.yaml"
      assert_includes entries.keys, "exit-pack/HANDOFF.md"
      assert_includes entries.keys, "exit-pack/opsd.exit-pack.json"
      assert_equal "v1.0.0", metadata.dig("module_release", "version")
      assert_equal "opsd.io/v2alpha1", metadata.dig("manifest", "apiVersion")
    end
  end

  def test_export_contains_only_supported_platform_artifacts
    Dir.mktmpdir("opsd-exit-pack") do |root|
      rendered_dir = File.join(root, "rendered")
      write_rendered_project(rendered_dir)
      artifacts = %w[
        opsd.layers.yaml bastion-access.md layers/20-monitoring/README.md
        layers/00-bootstrap/argocd/root-application.yaml layers/10-infrastructure/gateways/public.yaml
        layers/20-monitoring/loki.yaml platform/helm/argocd.yaml
      ]
      unrelated = %w[
        .env .terraform.lock.hcl terraform.tfstate terraform.tfstate.backup kubeconfig.yaml terraform.tfvars
        .terraform/modules/modules.json .terraform/providers/cache .git/config
        layers/40-applications/secret.yaml layers/00-bootstrap/argocd/kubeconfig.yaml
        platform/helm/local-secret.yaml platform/helm/.terraform/cache
      ]
      (artifacts + unrelated).each do |relative_path|
        path = File.join(rendered_dir, relative_path)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, "synthetic content\n")
      end
      archive = File.join(root, "platform.tar.gz")

      metadata = OPSd::ExitPackExporter.new.export(rendered_dir, archive)
      entries = archive_entries(archive)
      relative = entries.keys.map { |path| path.delete_prefix("exit-pack/") }
      assert_empty artifacts - relative
      assert_empty unrelated & relative
      assert_equal relative.sort - ["opsd.exit-pack.json"], metadata.fetch("artifacts").map { |file| file.fetch("path") }.sort
      metadata.fetch("artifacts").each do |file|
        assert_equal entries.fetch("exit-pack/#{file.fetch('path')}").bytesize, file.fetch("bytes")
      end
    end
  end

  def test_export_pins_standard_and_synced_module_sources_without_editing_rendered_files
    Dir.mktmpdir("opsd-exit-pack") do |root|
      rendered_dir = File.join(root, "rendered")
      write_rendered_project(rendered_dir)
      repo = "https://github.com/opsd-io/modules-digitalocean.git"
      commit = "a" * 40
      local_sources = ["../modules/digitalocean/modules/vpc", "/workspace/modules/digitalocean//modules/vpc",
                       "../../tmp/workspace/modules/digitalocean/modules/vpc"]
      sources = ["git::#{repo}//modules/vpc?ref=v1.0.0", *local_sources]
      main_tf = sources.each_with_index.map do |source, index|
        "module \"vpc_#{index}\" {\n  source = \"#{source}\"\n}\n"
      end.join
      path = File.join(rendered_dir, "main.tf")
      File.write(path, main_tf)
      archive = File.join(root, "platform.tar.gz")

      metadata = OPSd::ExitPackExporter.new.export(rendered_dir, archive)
      source = archive_entries(archive).fetch("exit-pack/main.tf")
      assert_equal sources.length, source.scan("git::#{repo}//modules/vpc?ref=#{commit}").length
      assert_equal main_tf, File.read(path)
      assert_equal commit, metadata.dig("module_release", "commit")
      assert_equal source.bytesize, metadata.fetch("artifacts").find { |entry| entry["path"] == "main.tf" }.fetch("bytes")
    end
  end

  def test_export_rejects_one_inconsistent_source_among_valid_modules
    Dir.mktmpdir("opsd-exit-pack") do |root|
      rendered = File.join(root, "rendered")
      write_rendered_project(rendered)
      main = File.join(rendered, "main.tf")
      archive = File.join(root, "new", "handoff.tar.gz")
      repo = "https://github.com/opsd-io/modules-digitalocean.git"
      valid = %Q(source = "git::#{repo}//modules/vpc?ref=#{"a" * 40}")
      [
        valid.sub(repo, "https://example.invalid/other.git"),
        valid.sub("a" * 40, "b" * 40),
        valid.sub("a" * 40, "a" * 8),
        valid.sub(/\?ref=[a-f0-9]+/, ""),
        'source = "../modules/other/modules/vpc"',
        'source = var.repository',
        "#{valid}\n  #{valid}",
        ""
      ].each do |bad|
        content = <<~HCL
          module "first" {
            #{valid}
          }
          module "second" {
            #{bad}
          }
        HCL
        File.write(main, content)
        error = assert_raises(RuntimeError) { OPSd::ExitPackExporter.new.export(rendered, archive) }
        assert_includes error.message, "main.tf"
        assert_equal content, File.read(main)
        refute File.exist?(File.dirname(archive))
      end
    end
  end

  def test_export_rejects_an_unpinned_local_module_source_before_creating_an_archive
    Dir.mktmpdir("opsd-exit-pack") do |root|
      rendered_dir = File.join(root, "rendered")
      write_rendered_project(rendered_dir)
      lock = File.join(rendered_dir, "opsd.lock.yaml")
      File.write(lock, File.read(lock).sub("a" * 40, "abc123"))
      File.write(File.join(rendered_dir, "main.tf"), <<~HCL)
        module "vpc" {
          source = "../modules/digitalocean/modules/vpc"
        }
      HCL
      archive = File.join(root, "platform.tar.gz")

      error = assert_raises(RuntimeError) { OPSd::ExitPackExporter.new.export(rendered_dir, archive) }

      assert_match(/full commit/, error.message)
      refute File.exist?(archive)
    end
  end

  def test_export_removes_the_legacy_placeholder_and_rejects_an_explicit_provider_token
    Dir.mktmpdir("opsd-exit-pack") do |root|
      rendered_dir = File.join(root, "rendered")
      write_rendered_project(rendered_dir)
      tfvars = File.join(rendered_dir, "opsd.auto.tfvars")
      legacy = "digitalocean_token  = \"set-via-TF_VAR_digitalocean_token\"\nname = \"demo\"\n"
      File.write(tfvars, legacy)
      archive = File.join(root, "legacy.tar.gz")
      exporter = OPSd::ExitPackExporter.new
      exporter.export(rendered_dir, archive)
      assert_equal "name = \"demo\"\n", archive_entries(archive).fetch("exit-pack/opsd.auto.tfvars")
      assert_equal legacy, File.read(tfvars)

      File.write(tfvars, "digitalocean_token = \"synthetic-token\"\n")
      unsafe = File.join(root, "unsafe.tar.gz")
      error = assert_raises(RuntimeError) { exporter.export(rendered_dir, unsafe) }
      assert_match(/Supply the token separately/, error.message)
      refute_includes error.message, "synthetic-token"
      refute File.exist?(unsafe)
    end
  end

  def test_export_rejects_symlink_artifacts_and_output_paths_into_the_rendered_directory
    Dir.mktmpdir("opsd-exit-pack") do |root|
      rendered_dir = File.join(root, "rendered")
      write_rendered_project(rendered_dir)
      alias_dir = File.join(root, "alias")
      File.symlink(rendered_dir, alias_dir)
      source = File.join(root, "outside.txt")
      File.write(source, "synthetic external file")
      File.symlink(source, File.join(rendered_dir, "bastion-access.md"))
      archive = File.join(root, "exit-pack.tar.gz")
      exporter = OPSd::ExitPackExporter.new

      error = assert_raises(RuntimeError) { exporter.export(rendered_dir, archive) }
      assert_match(/must not be a symlink/, error.message)
      refute File.exist?(archive)

      error = assert_raises(RuntimeError) { exporter.export(rendered_dir, File.join(alias_dir, "new", "exit-pack.tar.gz")) }
      assert_match(/outside the rendered directory/, error.message)
      refute File.exist?(File.join(rendered_dir, "new"))
    end
  end

  def test_provider_lock_is_transferred_separately
    Dir.mktmpdir do |dir|
      root = Pathname(dir)
      project = root.join("source")
      write_rendered_project(project)
      project.join(".terraform.lock.hcl").write("private deployment lock")
      archive = root.join("pack.tar.gz")
      OPSd::ExitPackExporter.new.export(project, archive)
      entries = archive_entries(archive)
      refute_includes entries.keys, "exit-pack/.terraform.lock.hcl"
      notes = entries.fetch("exit-pack/HANDOFF.md")
      assert_includes notes, "New preview only"
      guide = File.read(File.expand_path("../docs/how-to/take-over-environment.md", __dir__))
      assert_includes notes, guide[guide.index("## Take over")..].strip
      assert_includes notes, "workspace show"
      assert_includes notes, "plan -input=false -detailed-exitcode"
    end
  end

  %w[terraform tofu].each do |engine|
    define_method("test_#{engine}_restores_the_reviewed_provider_without_upgrading") do
      skip "#{engine} missing" unless system("command -v #{engine} >/dev/null")

      Dir.mktmpdir do |dir|
        root = Pathname(dir)
        # Keep version-manager shims on the same engines in the extracted directories.
        FileUtils.cp(File.expand_path("../.tool-versions", __dir__), root)
        project = root.join("source")
        write_rendered_project(project)
        project.join("main.tf").write(<<~HCL)
          terraform {
            required_providers {
              digitalocean = {
                source = "digitalocean/digitalocean"
                version = "~> 2.78"
              }
            }
          }
        HCL
        project.join("outputs.tf").write("")
        archive = root.join("pack.tar.gz")
        OPSd::ExitPackExporter.new.export(project, archive)
        entries = archive_entries(archive)
        notes = entries.fetch("exit-pack/HANDOFF.md")
        # Only init needs a package. Never execute the fixture as a provider.
        restore = notes.split("```bash\n").fetch(1).split(" &&\n  \"$engine\" validate").first
        restore = restore.sub("engine=tofu", "engine=#{engine}")
        host = engine == "tofu" ? "registry.opentofu.org" : "registry.terraform.io"
        platform = JSON.parse(IO.popen([engine, "version", "-json"], &:read)).fetch("platform")
        mirror = root.join("mirror", host, "digitalocean/digitalocean")
        package = lambda do |version|
          path = mirror.join(version, platform, "terraform-provider-digitalocean_v#{version}")
          path.dirname.mkpath
          path.write("fixture #{version}")
          path.chmod(0o755)
        end
        config = root.join("cli.rc")
        config.write(<<~HCL)
          provider_installation {
            filesystem_mirror {
              path = "#{root.join('mirror')}"
            }
          }
        HCL
        lock = root.join("approved.hcl")
        env = { "TF_CLI_CONFIG_FILE" => config.to_s, "PROVIDER_LOCK" => lock.to_s,
                "TF_DATA_DIR" => nil, "TF_PLUGIN_CACHE_DIR" => nil, "CHECKPOINT_DISABLE" => "1" }
        run_init = lambda do |name, script, expected|
          target = root.join(name)
          target.mkdir
          out, status = Open3.capture2e("tar", "-xzf", archive.to_s, "-C", target.to_s)
          assert status.success?, out
          pack = target.join("exit-pack")
          out, status = Open3.capture2e(env, "sh", "-ec", script, chdir: pack.to_s)
          assert_equal expected, status.success?, "#{name}: #{out}"
          pack.join(".terraform.lock.hcl")
        end

        package.call("2.78.0")
        preview = run_init.call("preview", "#{engine} init -backend=false -input=false", true)
        refute run_init.call("missing", restore, false).exist?
        lock.write(preview.read)
        package.call("2.79.0")
        assert_equal preview.read, run_init.call("takeover", restore, true).read
        installed = root.join("takeover/exit-pack/.terraform/providers", host, "digitalocean/digitalocean")
        assert_equal ["2.78.0"], installed.children.map { |path| path.basename.to_s }
        assert_match(/version\s+= "2.79.0"/, run_init.call("new", "#{engine} init -backend=false -input=false", true).read)
        package.call("2.77.0")
        lock.write(preview.read.sub("2.78.0", "2.77.0"))
        assert_equal lock.read, run_init.call("incompatible", restore, false).read
        lock.write(preview.read)
        mirror.join("2.78.0", platform, "terraform-provider-digitalocean_v2.78.0").write("changed")
        assert_equal lock.read, run_init.call("checksum", restore, false).read
      end
    end
  end

  private

  def write_rendered_project(rendered_dir, name: "demo")
    FileUtils.mkdir_p(rendered_dir)

    File.write(File.join(rendered_dir, "opsd.manifest.yaml"), <<~YAML)
      apiVersion: opsd.io/v2alpha1
      kind: Environment
      metadata:
        name: #{name}
        environment: development
        region: fra1
      spec:
        provider: digitalocean
        origin:
          blueprint: demo-blueprint
          variant: vm
          modules:
            repo: https://github.com/opsd-io/modules-digitalocean.git
            version: v1.0.0
            commit: #{"a" * 40}
        defaults: {}
        compute_groups: []
        nodes: []
        databases: []
        caches: []
        load_balancers: []
        object_storage: []
        cdn_endpoints: []
        policies: {}
    YAML

    File.write(File.join(rendered_dir, "opsd.lock.yaml"), <<~YAML)
      provider_modules:
        provider: digitalocean
        repo: https://github.com/opsd-io/modules-digitalocean.git
        version: v1.0.0
        commit: #{"a" * 40}
        resolved_at: "2026-07-28T00:00:00Z"
      opsd_cli:
        version: 0.0.0-test
    YAML

    File.write(File.join(rendered_dir, "opsd.auto.tfvars"), "name = \"demo\"\n")
    File.write(File.join(rendered_dir, "main.tf"), "terraform {}\n")
    File.write(File.join(rendered_dir, "variables.tf"), "variable \"name\" {}\n")
    File.write(File.join(rendered_dir, "outputs.tf"), "output \"name\" {}\n")
    File.write(File.join(rendered_dir, "README.md"), "# Rendered stack\n")
    File.write(File.join(rendered_dir, "scenario.json"), JSON.pretty_generate({ "id" => "demo" }))
    File.write(File.join(rendered_dir, "tofu.tfvars.example"), "name = \"demo\"\n")
  end

  def archive_entries(path)
    entries = {}

    Zlib::GzipReader.open(path) do |gzip|
      Gem::Package::TarReader.new(gzip) do |tar|
        tar.each do |entry|
          next unless entry.file?

          entries[entry.full_name] = entry.read
        end
      end
    end

    entries
  end
end
