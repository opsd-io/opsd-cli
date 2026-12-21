# frozen_string_literal: true

require "minitest/autorun"
require_relative "../scripts/ci/qualify_candidate"
require_relative "../scripts/release/version_guides"

class CandidateQualificationTest < Minitest::Test
  # A release candidate can legitimately be newer than the downloadable CLI.
  VERSION = "0.5.1"
  PREVIOUS = "0.5.0"

  def setup
    @dist = Pathname(Dir.mktmpdir("opsd candidate test "))
    @candidate = CandidateQualification.new("v#{VERSION}", @dist)
  end

  def teardown
    FileUtils.remove_entry(@dist)
  end

  def test_both_archives_must_carry_the_candidate_quickstart
    package("linux_amd64")
    package("darwin_arm64")
    capture_io { @candidate.run("all") }

    package("darwin_arm64") do |root|
      guide = root.join("docs/getting-started/quickstart.md")
      guide.write(guide.read.gsub(VERSION, PREVIOUS))
    end
    error = assert_raises(RuntimeError) { capture_io { @candidate.run("all") } }
    assert_includes error.message, "darwin_arm64.tar.gz"
    assert_includes error.message, "quickstart.md"
  end

  def test_bad_checksum_is_rejected_before_extraction
    archive = package("linux_amd64")
    archive.open("ab") { |file| file.write("changed") }
    error = assert_raises(RuntimeError) { @candidate.run("linux_amd64") }
    assert_includes error.message, "SHA-256"
  end

  def test_native_launcher_must_report_the_exact_version
    package("darwin_arm64") do |root|
      root.join("bin/opsd").write("#!/bin/sh\necho #{PREVIOUS}\n")
    end
    error = assert_raises(RuntimeError) { @candidate.run("darwin_arm64") }
    assert_includes error.message, VERSION
    assert_includes error.message, PREVIOUS
  end

  private

  def package(platform)
    root = @dist.join("opsd_#{VERSION}_#{platform}")
    FileUtils.rm_rf(root)
    root.mkdir
    %w[README.md CONTRIBUTING.md docs].each { |name| FileUtils.cp_r(PublishedJourney::ROOT.join(name), root) }
    ReleaseGuides.render(root, VERSION)
    %w[bin/opsd runtime/bin/ruby].each do |name|
      file = root.join(name)
      file.dirname.mkpath
      file.write("#!/bin/sh\nexit 1\n")
      file.chmod(0o755)
    end
    os, arch = platform.split("_")
    root.join("release.json").write(JSON.generate(version: VERSION, os:, arch:, ruby_runtime: "runtime"))
    yield root if block_given?
    archive = @dist.join("#{root.basename}.tar.gz")
    assert system("tar", "-czf", archive.to_s, "-C", @dist.to_s, root.basename.to_s)
    File.write("#{archive}.sha256", "#{Digest::SHA256.file(archive).hexdigest}  #{archive.basename}\n")
    archive
  end
end
