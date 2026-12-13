# frozen_string_literal: true

require "json"
require "pathname"
require "rubygems/package"
require "zlib"
require "yaml"

require_relative "manifest"
require_relative "platform_renderer"
require_relative "version"

module OPSd
  class ExitPackExporter
    REQUIRED_ARTIFACTS = %w[
      opsd.manifest.yaml
      opsd.lock.yaml
      opsd.auto.tfvars
      main.tf
      variables.tf
      outputs.tf
      README.md
      scenario.json
      tofu.tfvars.example
    ].freeze

    OPTIONAL_ARTIFACTS = %w[
      opsd.layers.yaml
      bastion-access.md
      layers/00-bootstrap/argocd/argocd-cm.yaml
      layers/00-bootstrap/argocd/root-application.yaml
      layers/10-infrastructure/external-dns.yaml
      layers/10-infrastructure/external-secrets.yaml
      layers/10-infrastructure/gateways/public.yaml
      layers/10-infrastructure/gateways/private.yaml
      layers/10-infrastructure/gateways/certificates/cert-manager.yaml
      layers/10-infrastructure/gateways/certificates/cluster-issuer.yaml
      layers/10-infrastructure/gateways/certificates/public.yaml
      layers/10-infrastructure/gateways/certificates/private.yaml
    ].concat(
      Manifest::KUBERNETES_LAYERS.flat_map do |layer|
        [
          "layers/#{layer.fetch('directory')}/README.md",
          "layers/00-bootstrap/argocd/applications/#{layer.fetch('id')}.yaml",
          "layers/00-bootstrap/argocd/projects/#{layer.fetch('id')}.yaml"
        ]
      end,
      PlatformRenderer::MONITORING_CHARTS.map { |id| "layers/20-monitoring/#{id}.yaml" },
      (%w[argocd cert-manager external-dns external-secrets] + PlatformRenderer::MONITORING_CHARTS)
        .map { |id| "platform/helm/#{id}.yaml" }
    ).freeze

    def export(rendered_path, output_path)
      rendered_root = Pathname(rendered_path).expand_path
      archive_path = Pathname(output_path).expand_path

      raise "Rendered directory not found: #{rendered_root}" unless rendered_root.directory?
      raise "Refusing to overwrite existing file: #{archive_path}" if archive_path.exist? || archive_path.symlink?

      rendered_root = rendered_root.realpath
      if descendant_or_same?(resolved_output_path(archive_path), rendered_root)
        raise "Exit pack output must be outside the rendered directory"
      end

      artifacts = read_artifacts(rendered_root)
      manifest = YAML.safe_load(artifacts.fetch("opsd.manifest.yaml"))
      lock = YAML.safe_load(artifacts.fetch("opsd.lock.yaml"))
      provider_modules = lock.fetch("provider_modules", {})
      artifacts["opsd.auto.tfvars"] = without_provider_token(artifacts.fetch("opsd.auto.tfvars"))
      metadata = metadata_for(manifest, provider_modules)
      artifacts["HANDOFF.md"] = handoff_notes_for(metadata)
      metadata["artifacts"] = artifacts.map { |path, content| { "path" => path, "bytes" => content.bytesize } }

      archive_path.dirname.mkpath
      write_archive(archive_path, artifacts, metadata)
      metadata
    end

    private

    def read_artifacts(rendered_root)
      artifacts = (REQUIRED_ARTIFACTS + OPTIONAL_ARTIFACTS).sort.each_with_object({}) do |relative_path, files|
        source = rendered_root
        Pathname(relative_path).each_filename do |part|
          source = source.join(part)
          raise "Exit pack artifact must not be a symlink: #{relative_path}" if source.symlink?
        end
        files[relative_path] = source.binread if source.file?
      end

      missing = REQUIRED_ARTIFACTS - artifacts.keys
      unless missing.empty?
        raise "Rendered directory is missing required artifacts: #{missing.join(', ')}"
      end

      artifacts
    end

    def without_provider_token(content)
      # Older CLI renders wrote a placeholder that overrides TF_VAR_digitalocean_token.
      content = content.gsub(/^[ \t]*digitalocean_token[ \t]*=[ \t]*"set-via-TF_VAR_digitalocean_token"[ \t]*(?:\r?\n|\z)/, "")
      if content.match?(/^[ \t]*digitalocean_token[ \t]*=/)
        raise "Remove the digitalocean_token assignment from opsd.auto.tfvars before exporting. Supply the token separately."
      end

      content
    end

    def metadata_for(manifest, provider_modules)
      {
        "format" => "opsd.exit-pack",
        "format_version" => 1,
        "opsd_version" => OPSd::VERSION,
        "manifest" => {
          "apiVersion" => manifest["apiVersion"],
          "kind" => manifest["kind"],
          "provider" => manifest.dig("spec", "provider"),
          "blueprint" => manifest.dig("spec", "origin", "blueprint"),
          "variant" => manifest.dig("spec", "origin", "variant")
        },
        "module_release" => {
          "provider" => provider_modules["provider"],
          "repo" => provider_modules["repo"],
          "version" => provider_modules["version"],
          "commit" => provider_modules["commit"]
        }
      }
    end

    def write_archive(path, artifacts, metadata)
      with_source_date_epoch(0) do
        File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
          Zlib::GzipWriter.wrap(file) do |gzip|
            gzip.mtime = 0
            gzip.orig_name = ""
            gzip.comment = ""

            Gem::Package::TarWriter.new(gzip) do |tar|
              tar.mkdir("exit-pack", 0o755)
              directories = { "exit-pack" => true }
              write_entry(tar, directories, "exit-pack/opsd.exit-pack.json", JSON.pretty_generate(metadata) + "\n")
              artifacts.each do |relative_path, content|
                write_entry(tar, directories, "exit-pack/#{relative_path}", content)
              end
            end
          end
        rescue StandardError
          path.unlink
          raise
        end
      end
    end

    def resolved_output_path(path)
      tail = [path.basename]
      parent = path.dirname
      until parent.exist?
        tail.unshift(parent.basename)
        parent = parent.dirname
      end
      parent.realpath.join(*tail)
    end

    def handoff_notes_for(metadata)
      <<~MD
        # OPSd Exit Pack

        This archive packages a client-owned OpenTofu handoff that can be used without OPSd runtime access.

        ## Included Artifacts

        - `opsd.manifest.yaml`
        - `opsd.lock.yaml`
        - `opsd.auto.tfvars`
        - `main.tf`
        - `variables.tf`
        - `outputs.tf`
        - `README.md`
        - `scenario.json`
        - `tofu.tfvars.example`

        ## Versions

        - OPSd CLI: #{metadata.fetch("opsd_version")}
        - Manifest API: #{metadata.dig("manifest", "apiVersion")}
        - Provider module: #{metadata.dig("module_release", "version")}

        ## Next Steps

        1. Extract the archive and run `cd exit-pack`.
        2. Run `tofu init -backend=false -input=false` and `tofu validate` for a configuration check.
        3. Before planning changes to an existing environment, reconnect its existing backend
           and state. Supply `TF_VAR_digitalocean_token` separately and review the plan.

        The archive omits state, credential files, kubeconfig and tool caches. Review the
        included configuration and platform manifests for sensitive values before sharing.
      MD
    end

    def write_entry(tar, directories, path, content)
      Pathname(path).dirname.ascend.to_a.reverse_each do |parent|
        name = parent.to_s
        next if name == "." || directories[name]

        tar.mkdir(name, 0o755)
        directories[name] = true
      end
      tar.add_file_simple(path, 0o644, content.bytesize) { |io| io.write(content) }
    end

    def descendant_or_same?(child, parent)
      child = child.expand_path
      parent = parent.expand_path
      child == parent || child.to_s.start_with?("#{parent}/")
    end

    def with_source_date_epoch(epoch)
      previous = ENV["SOURCE_DATE_EPOCH"]
      ENV["SOURCE_DATE_EPOCH"] = epoch.to_s
      yield
    ensure
      ENV["SOURCE_DATE_EPOCH"] = previous
    end
  end
end
