# frozen_string_literal: true

require "digest"
require "json"
require "pathname"
require "rubygems"
require "rubygems/package"
require "zlib"
require "yaml"
require "uri"

require_relative "manifest"
require_relative "manifest_yaml"
require_relative "module_lock"
require_relative "module_sources"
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
      [ApplicationChart::OUTPUT],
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
      manifest = ManifestYaml.load(artifacts.fetch("opsd.manifest.yaml"), "opsd.manifest.yaml")
      lock = ManifestYaml.load(artifacts.fetch("opsd.lock.yaml"), "opsd.lock.yaml")
      origin = manifest.dig("spec", "origin", "modules")
      raise "Missing spec.origin.modules in opsd.manifest.yaml" unless origin.is_a?(Hash)

      provider_modules = ModuleLock.provider_pin!(lock, provider: manifest.dig("spec", "provider"), origin:)
      artifacts["main.tf"] = portable_main_tf(artifacts.fetch("main.tf"), provider_modules)
      artifacts["opsd.auto.tfvars"] = without_provider_token(artifacts.fetch("opsd.auto.tfvars"))
      metadata = metadata_for(manifest, provider_modules, manifest_bytes: artifacts.fetch("opsd.manifest.yaml"))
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

    def portable_main_tf(content, pin)
      sources = ModuleSources.new(pin)
      sources.transform(content) do |_source, path|
        pinned_module_source(sources.repo, path, pin.fetch("commit"))
      end
    end

    def pinned_module_source(repo, path, commit)
      repo = repo.sub(/\A(git@[a-zA-Z0-9.-]+):/, 'ssh://\1/')
      uri = URI.parse(repo)
      if %w[https ssh].include?(uri.scheme) && uri.host && !uri.path.to_s.empty? &&
         !uri.query && !uri.fragment && uri.password.nil? &&
         (uri.scheme != "https" || uri.userinfo.nil?) &&
         Manifest::GIT_COMMIT_PATTERN.match?(commit.to_s)
        return "git::#{repo}//#{path}?ref=#{commit}"
      end

      raise "Exit pack requires a remote HTTPS or SSH provider module repository and a full commit in opsd.lock.yaml."
    rescue URI::InvalidURIError
      raise "Exit pack requires a valid remote provider module repository in opsd.lock.yaml."
    end

    def without_provider_token(content)
      # Older CLI renders wrote a placeholder that overrides TF_VAR_digitalocean_token.
      content = content.gsub(/^[ \t]*digitalocean_token[ \t]*=[ \t]*"set-via-TF_VAR_digitalocean_token"[ \t]*(?:\r?\n|\z)/, "")
      if content.match?(/^[ \t]*digitalocean_token[ \t]*=/)
        raise "Remove the digitalocean_token assignment from opsd.auto.tfvars before exporting. Supply the token separately."
      end

      content
    end

    def metadata_for(manifest, provider_modules, manifest_bytes:)
      {
        "format" => "opsd.exit-pack",
        "format_version" => 1,
        "opsd_version" => OPSd::VERSION,
        "manifest" => {
          "apiVersion" => manifest["apiVersion"],
          "kind" => manifest["kind"],
          "provider" => manifest.dig("spec", "provider"),
          "blueprint" => manifest.dig("spec", "origin", "blueprint"),
          "variant" => manifest.dig("spec", "origin", "variant"),
          "name" => manifest.dig("metadata", "name"),
          "environment" => manifest.dig("metadata", "environment"),
          "region" => manifest.dig("metadata", "region"),
          "sha256" => Digest::SHA256.hexdigest(manifest_bytes)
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

        ## Environment identity

        - Name: #{metadata.dig("manifest", "name")}
        - Environment: #{metadata.dig("manifest", "environment")}
        - Region: #{metadata.dig("manifest", "region")}
        - Manifest SHA-256: #{metadata.dig("manifest", "sha256")}

        ## New preview only

        Extract into an empty directory and run `cd exit-pack`. For a new
        preview run `tofu init -backend=false -input=false` and `tofu validate`.
        This may select newer providers. Keep the new lock for that preview only.
        Configure separate Git access for private modules.

        ## Take over an existing environment

        ### Confirm the Exit Pack identity

        Before using the pack, compare `manifest.name`, `manifest.environment`, and
        `manifest.region` in `exit-pack/opsd.exit-pack.json` with the deployment
        record. Recalculate SHA-256 from the exact included `opsd.manifest.yaml` bytes
        and compare it with `manifest.sha256`. Stop if any value differs.

        Older format version 1 packs can omit these fields. For an older pack, read
        the identity from `opsd.manifest.yaml`, calculate its digest directly, and
        confirm both with the owner before continuing. Missing metadata fields do not
        prove which deployment the archive describes.

        `opsd.lock.yaml` pins module source revisions. It does not select provider
        binaries. The archive excludes `.terraform.lock.hcl`. Ask the owner for the
        original provider lock from the reviewed deployment revision, separately from
        the archive. Verify its digest against the deployment record, including the
        provider addresses, versions and checksums for your platform. Use the same
        engine and version as the original deployment. Do not switch registries.

        Start in a **fresh** extracted `exit-pack` directory, without a preview lock
        or cache. Set `PROVIDER_LOCK` to the absolute path of that verified file and
        choose `tofu` or `terraform` to match the deployment. No OPSd installation is
        required.

        ```bash
        engine=tofu
        test -s "$PROVIDER_LOCK" &&
          test ! -e .terraform.lock.hcl &&
          cp "$PROVIDER_LOCK" .terraform.lock.hcl &&
          "$engine" init -backend=false -input=false -lockfile=readonly &&
          cmp "$PROVIDER_LOCK" .terraform.lock.hcl &&
          "$engine" validate
        ```

        Stop on any error, missing provider, checksum mismatch or unverifiable lock.
        Compare the installed selections with the approved lock. Do not regenerate
        the lock or use `-upgrade` to work around a failure.

        Only with the owner's approval, restore the original backend configuration
        and supply credentials separately. Verify the account, backend, state key
        and workspace against the deployment record. Initialize with
        `init -input=false -lockfile=readonly` and select the existing workspace.
        Check `workspace show` and compare `state list` and resource IDs with the
        owner's inventory. Stop if state is empty, unexpected or unverifiable. Never
        create a workspace or migrate state to bypass a mismatch.

        With state locking enabled and the original inputs, require
        `plan -input=false -detailed-exitcode` to exit **0** (no changes).
        Stop on 1 (error) or 2 (changes) and reconcile with the owner before
        proceeding. Keep state, plans and credentials private.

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
