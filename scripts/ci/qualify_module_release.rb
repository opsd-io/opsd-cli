# frozen_string_literal: true

require "json"
require "open3"
require "pathname"
require "tmpdir"
require "yaml"

require_relative "../../lib/opsd/contract_store"
require_relative "../../lib/opsd/lifecycle_verifier"

module OPSd
  # Qualify the CLI's actual online default against a published release.
  # Never pass the selected tag to the CLI: that would hide resolver drift.
  class ModuleReleaseQualification
    REPOSITORY = "opsd-io/modules-digitalocean"
    URL = "https://github.com/#{REPOSITORY}.git"
    ROOT = Pathname(__dir__).join("../..").realpath
    POLICY_VERSION = "2"
    SHA = /\A[0-9a-f]{40}\z/

    def run
      cli = ENV.fetch("HEAD_SHA")
      raise "Checkout does not match the release PR head" unless SHA.match?(cli) && command("git", "rev-parse", "HEAD") == cli

      tests = command("gh", "api", "repos/opsd-io/integration-tests/commits/main", "--jq", ".sha")
      raise "Cannot resolve the integration test revision" unless SHA.match?(tests)

      tag = command("gh", "api", "repos/#{REPOSITORY}/releases/latest", "--jq", ".tag_name")
      raise "Expected a published stable DigitalOcean modules release, got #{tag.inspect}" unless /\Av\d+\.\d+\.\d+\z/.match?(tag)

      ref = "refs/tags/#{tag}"
      refs = command("git", "ls-remote", "--tags", URL, ref, "#{ref}^{}")
      pin = { "cli" => cli, "tests" => tests, "tag" => tag, "modules" => resolve_tag(ref, refs),
              "tofu_version" => JSON.parse(command("tofu", "version", "-json")).fetch("terraform_version"),
              "policy_version" => POLICY_VERSION }
      record = Pathname(ENV.fetch("RUNNER_TEMP")).join("release-pair.json")
      File.open(ENV.fetch("GITHUB_STEP_SUMMARY"), "a") do |summary|
        summary.puts "### Release qualification", "", "- CLI `#{cli}`", "- DigitalOcean modules `#{tag}` at `#{pin['modules']}`",
                     "- Integration tests `#{tests}`", "- OpenTofu `#{pin['tofu_version']}`", "- Managed policies `#{pin['policy_version']}`"
      end
      initial = first_execution?(cli)
      unless initial
        command("gh", "run", "download", ENV.fetch("GITHUB_RUN_ID"), "--name", "release-pair", "--dir", record.dirname.to_s)
        unless record.file? && JSON.parse(record.read) == pin
          raise "Release pair changed or unavailable. Start a new qualification run on the release PR."
        end
      end

      verify_lifecycle(pin)
      verify_default(pin)
      record.write(JSON.pretty_generate(pin)) if initial
      File.open(ENV.fetch("GITHUB_OUTPUT"), "a") do |output|
        output.puts "record-pair=#{initial}", "modules-sha=#{pin.fetch('modules')}", "tests-sha=#{tests}"
      end
    end

    private

    # Approving a bot PR can advance the attempt counter before any job has run.
    # A missing artifact alone is never evidence that this is the first execution.
    def first_execution?(cli)
      attempt = ENV.fetch("GITHUB_RUN_ATTEMPT")
      return true if attempt == "1"
      return false unless attempt == "2"

      path = "repos/#{ENV.fetch('GITHUB_REPOSITORY')}/actions/runs/#{ENV.fetch('GITHUB_RUN_ID')}/attempts/1"
      previous = JSON.parse(command("gh", "api", path))
      return false unless previous.fetch("conclusion") == "action_required" && previous.fetch("head_sha") == cli

      JSON.parse(command("gh", "api", "#{path}/jobs")).fetch("total_count") == 0
    end

    def resolve_tag(ref, listing)
      refs = listing.lines.to_h do |line|
        sha, name = line.split
        [name, sha]
      end
      # Annotated tags have a tag-object SHA and a separate peeled commit.
      commit = refs.fetch("#{ref}^{}", refs[ref])
      raise "Unable to resolve published DigitalOcean modules #{ref} to a commit" unless SHA.match?(commit.to_s)

      commit
    end

    def verify_lifecycle(pin)
      snapshot = { "provider" => "digitalocean", "provider_version" => pin.fetch("tag"),
                   "tofu_version" => pin.fetch("tofu_version"), "policy_version" => pin.fetch("policy_version") }
      verifier = LifecycleVerifier.new(contract_store: ContractStore.new(app_root: ROOT))
      findings = verifier.verify(snapshot)
      return if findings.empty?

      # A developer may inspect a deprecated stack, but a new release must qualify supported versions.
      details = findings.map { |finding| "[#{finding.code}] #{finding.message}" }
      raise "Release lifecycle check failed. Review docs/contract.yaml.\n#{details.join("\n")}"
    end

    def verify_default(pin)
      Dir.mktmpdir("opsd-release-check-") do |directory|
        root = Pathname(directory).realpath
        env = { "OPSD_APP_ROOT" => ROOT.to_s, "OPSD_WORKSPACE_ROOT" => root.to_s, "OPSD_PROFILE" => "qualification",
                "PATH" => ENV.fetch("PATH"), "HOME" => root.to_s, "GIT_TERMINAL_PROMPT" => "0" }
        cli = [env, ROOT.join("bin/opsd").to_s]
        options = { chdir: root.to_s, unsetenv_others: true }
        command(*cli, "config", "profile", "create", "qualification", **options, stdin_data: "digitalocean\n\nfra1\n")
        command(*cli, "init", "blueprint", "kubernetes-foundation", "demo.yaml", "--variant", "kubernetes", **options)
        command(*cli, "validate", "manifest", "demo.yaml", **options)
        command(*cli, "render", "manifest", "demo.yaml", "--output", "preview", **options)
        check_selection(pin, YAML.safe_load_file(root.join("demo.yaml")).dig("spec", "origin", "modules"), "manifest")
        %w[opsd.lock.yaml preview/opsd.lock.yaml].each do |file|
          check_selection(pin, YAML.safe_load_file(root.join(file))["provider_modules"], file)
        end
      end
    end

    def check_selection(pin, source, location)
      expected = { "repo" => URL, "version" => pin.fetch("tag"), "commit" => pin.fetch("modules") }
      return if source.is_a?(Hash) && source.slice(*expected.keys) == expected

      raise "DigitalOcean modules mismatch in #{location}: expected #{expected.inspect}, got #{source.inspect}"
    end

    def command(*args, **options)
      stdout, stderr, status = Open3.capture3(*args, **options)
      raise "Release qualification failed (#{args.grep(String).first(3).join(' ')}): #{stderr.strip}" unless status.success?

      stdout.strip
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    OPSd::ModuleReleaseQualification.new.run
  rescue StandardError => e
    abort e.message
  end
end
