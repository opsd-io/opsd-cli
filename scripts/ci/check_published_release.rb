# frozen_string_literal: true

require_relative "quickstart_smoke"

# Run from the published tag. The pull-request smoke test can still target
# an earlier release while this one exercises the new public download.
class InstalledRelease < PublishedJourney
  def run(tag)
    raise "Expected vX.Y.Z" unless tag.match?(/\Av\d+\.\d+\.\d+\z/)

    version = tag.delete_prefix("v")
    installer = @home.join("install-opsd.sh")
    command("curl", "-fsSL", "https://raw.githubusercontent.com/opsd-io/opsd-cli/#{tag}/scripts/install.sh",
            "-o", installer.to_s)
    raise "Installer differs from the tag" unless FileUtils.compare_file(ROOT.join("scripts/install.sh"), installer)

    # The installer downloads and verifies the platform-specific .sha256.
    command("sh", installer.to_s, "--version", version)
    @activation = 'source "$HOME/opsd/shell/bash/init.sh"'
    compare(version, command("bash", "-ec", "#{@activation}\nopsd version").strip)
    preview(version:)
    check_examples(@bundle, version:)
    compare("No changes", opsd("diff", "live", "--manifest", "demo.yaml").strip)
    export_handoff(version:)
    metadata = JSON.parse(@bundle.join("release.json").read)
    platform = RUBY_PLATFORM.include?("darwin") ? "darwin_arm64" : "linux_amd64"
    compare(platform, metadata.values_at("os", "arch").join("_"))
    compare(version, metadata.fetch("version"))
    puts "Verified opsd_#{version}_#{platform}.tar.gz and checksum, DigitalOcean #{MODULE_TAG} at #{MODULE_SHA}, diff and Exit Pack."
  end
end

if $PROGRAM_NAME == __FILE__
  Dir.mktmpdir("opsd-installed-") { |dir| InstalledRelease.new(Pathname(dir).realpath).run(ARGV.fetch(0)) }
end
