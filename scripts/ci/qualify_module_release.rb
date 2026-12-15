# frozen_string_literal: true

require "json"
require "open3"
require "pathname"
require "tmpdir"
require "yaml"

module OPSd
  # Qualify the CLI's actual online default against a published release.
  # Never pass the selected tag to the CLI: that would hide resolver drift.
  class ModuleReleaseQualification
    REPOSITORY = "opsd-io/modules-digitalocean"
    URL = "https://github.com/#{REPOSITORY}.git"
    ROOT = Pathname(__dir__).join("../..").realpath
    SHA = /\A[0-9a-f]{40}\z/

    def run
      cli = ENV.fetch("HEAD_SHA")
      raise "Checkout does not match the release PR head" unless SHA.match?(cli) && command("git", "rev-parse", "HEAD") == cli

      tag = command("gh", "api", "repos/#{REPOSITORY}/releases/latest", "--jq", ".tag_name")
      raise "Expected a published stable DigitalOcean modules release, got #{tag.inspect}" unless /\Av\d+\.\d+\.\d+\z/.match?(tag)

      ref = "refs/tags/#{tag}"
      refs = command("git", "ls-remote", "--tags", URL, ref, "#{ref}^{}")
      pin = { "cli" => cli, "tag" => tag, "modules" => resolve_tag(ref, refs) }
      record = Pathname(ENV.fetch("RUNNER_TEMP")).join("release-pair.json")
      File.open(ENV.fetch("GITHUB_STEP_SUMMARY"), "a") do |summary|
        summary.puts "### Release qualification", "", "- CLI `#{cli}`", "- DigitalOcean modules `#{tag}` at `#{pin['modules']}`"
      end
      if ENV.fetch("GITHUB_RUN_ATTEMPT") != "1"
        unless record.file? && JSON.parse(record.read) == pin
          raise "Release pair changed or unavailable. Start a new qualification run on the release PR."
        end
      end

      verify_default(pin)
      record.write(JSON.pretty_generate(pin))
      File.open(ENV.fetch("GITHUB_OUTPUT"), "a") { |output| output.puts "modules-sha=#{pin.fetch('modules')}" }
    end

    private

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
