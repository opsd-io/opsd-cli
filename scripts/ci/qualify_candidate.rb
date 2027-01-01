# frozen_string_literal: true

require_relative "quickstart_smoke"
require_relative "../../lib/opsd/version"

# Exercise the exact extracted CLI on its native runner before publishing.
# Reuse the fixed Quickstart commands, never the installer or a published binary.
class CandidateJourney < PublishedJourney
  def run(bundle, version:, native:)
    check_examples(bundle, version:)
    return unless native

    @bundle = bundle
    @env["OPSD_APP_ROOT"] = bundle.to_s
    @activation = 'export PATH="$OPSD_APP_ROOT/bin:$PATH"'
    compare(version, opsd("version").strip)
    preview(version:)
    compare("No changes", opsd("diff", "live", "--manifest", "demo.yaml").strip)
    pack = export_handoff(version:)
    handoff(pack:)
    puts "Quickstart, diff and independent Exit Pack checks passed for CLI #{version}, DigitalOcean #{MODULE_TAG} (#{MODULE_SHA})"
  end
end

class CandidateQualification
  PLATFORMS = %w[linux_amd64 darwin_arm64].freeze

  def self.check_source!(tag, source_version: OPSd::VERSION, changelog: PublishedJourney::ROOT.join("CHANGELOG.md"))
    raise "Expected a vX.Y.Z tag" unless tag.match?(/\Av\d+\.\d+\.\d+\z/)

    expected = tag.delete_prefix("v")
    raise "source version #{source_version} disagrees with #{tag}" unless source_version == expected

    # An older matching entry must not hide a different release at the top.
    heading = changelog.each_line.find { |line| line.match?(/^## \[?\d/) }
    version = Regexp.escape(expected)
    unless heading&.match?(%r{^## (?:#{version}|\[#{version}\]\(\S+(?:/|\.\.\.)v#{version}\))(?=\s|$)})
      raise "CHANGELOG.md must start its release history with #{expected}"
    end

    expected
  end

  def self.check_release_pr!(title, **source)
    version = title[/\brelease (\d+\.\d+\.\d+)\z/, 1]
    raise "Expected a Release Please title ending in release X.Y.Z" unless version

    check_source!("v#{version}", **source)
  end

  def initialize(tag, directory, **source)
    @version = self.class.check_source!(tag, **source)
    @directory = Pathname(directory).realpath
  end

  def run(platform)
    raise "Unsupported candidate platform #{platform}" unless PLATFORMS.include?(platform) || platform == "all"

    # The publishing runner must inspect both archives without executing a
    # foreign runtime. The two native jobs have already run their own CLIs.
    native = platform != "all"
    platforms = native ? [platform] : PLATFORMS
    platforms.each do |target|
      archive = @directory.join("opsd_#{@version}_#{target}.tar.gz")
      verify_checksum(archive)
      Dir.mktmpdir("opsd-candidate-") do |tmp|
        home = Pathname(tmp).realpath
        bundle = extract(archive, home)
        verify_metadata(bundle, target)
        CandidateJourney.new(home).run(bundle, version: @version, native:)
      end
      puts "Verified #{archive.basename}"
    rescue StandardError => e
      raise "#{archive.basename}: #{e.message}"
    end
  end

  private

  def verify_checksum(archive)
    raise "missing archive" unless archive.file?

    expected = "#{Digest::SHA256.file(archive).hexdigest}  #{archive.basename}"
    checksum = Pathname("#{archive}.sha256")
    raise "missing or mismatched SHA-256" unless checksum.file? && checksum.read.chomp == expected
  end

  def extract(archive, home)
    raise "cannot extract archive" unless system("tar", "-xzf", archive.to_s, "-C", home.to_s)

    bundle = home.join(archive.basename(".tar.gz"))
    raise "expected one bundle root" unless home.children == [bundle] && bundle.directory? && !bundle.symlink?

    bundle
  end

  def verify_metadata(bundle, platform)
    os, arch = platform.split("_")
    expected = { "name" => "opsd", "version" => @version, "os" => os, "arch" => arch,
                 "ruby_version" => PublishedJourney::ROOT.join(".ruby-version").read.strip, "ruby_runtime" => "runtime" }
    metadata = JSON.parse(bundle.join("release.json").read)
    raise "release.json does not match #{expected.inspect}" unless metadata.slice(*expected.keys) == expected

    %w[bin/opsd runtime/bin/ruby].each do |name|
      raise "missing executable #{name}" unless bundle.join(name).executable?
    end
  end
end

if $PROGRAM_NAME == __FILE__
  abort "Usage: ruby scripts/ci/qualify_candidate.rb vX.Y.Z linux_amd64|darwin_arm64|all dist" unless ARGV.length == 3

  tag, platform, directory = ARGV
  begin
    CandidateQualification.new(tag, directory).run(platform)
  rescue StandardError => e
    abort "Candidate qualification failed: #{e.message}"
  end
end
