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
    @heading = "## [#{VERSION}](https://github.com/opsd-io/opsd-cli/compare/v#{PREVIOUS}...v#{VERSION}) (2026-12-21)"
    @candidate = candidate
  end

  def teardown
    FileUtils.remove_entry(@dist)
  end

  def test_source_and_changelog_must_match_the_exact_tag
    candidate(changelog: "## #{VERSION} - 2026-12-21")
    candidate(changelog: "## Unreleased\n\n#{@heading}")
    ["## Unreleased", "### #{VERSION}", "## #{VERSION}0", @heading.sub(VERSION, "#{VERSION}0"),
     @heading.sub(VERSION, PREVIOUS), @heading.sub("...v#{VERSION}", "...v#{PREVIOUS}"),
     "## #{VERSION}0\n#{@heading}"].each do |text|
      assert_includes assert_raises(RuntimeError) { candidate(changelog: text) }.message, "CHANGELOG.md"
    end
    assert_includes assert_raises(RuntimeError) { candidate(source_version: PREVIOUS) }.message, "source version"
    assert_raises(RuntimeError) { CandidateQualification.new("v#{VERSION}-rc1", @dist) }
  end

  def test_release_pr_detects_a_skipped_source_update_before_cloud_tests
    title = "chore(main): release #{VERSION}"
    check = CandidateQualification.method(:check_release_pr!)
    assert_equal VERSION, check.call(title, source_version: VERSION, changelog: @heading)
    error = assert_raises(RuntimeError) { check.call(title, source_version: PREVIOUS, changelog: @heading) }
    assert_includes error.message, "source version"
    assert_raises(RuntimeError) { check.call(title, source_version: VERSION, changelog: "## #{PREVIOUS}") }
    assert_raises(RuntimeError) { check.call("#{title}-rc1", source_version: VERSION, changelog: @heading) }
  end

  def test_missing_platform_stops_publication
    package("linux_amd64")
    error = assert_raises(RuntimeError) { capture_io { @candidate.run("all") } }
    assert_includes error.message, "darwin_arm64.tar.gz: missing archive"
  end

  def test_archive_version_and_platform_must_match_metadata
    { "version" => PREVIOUS, "os" => "darwin", "arch" => "arm64", "ruby_version" => "2.7.0" }.each do |field, wrong|
      package("linux_amd64") do |root|
        file = root.join("release.json")
        file.write(JSON.generate(JSON.parse(file.read).merge(field => wrong)))
      end
      error = assert_raises(RuntimeError) { @candidate.run("linux_amd64") }
      assert_includes error.message, "release.json"
    end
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

  def candidate(source_version: VERSION, changelog: @heading)
    CandidateQualification.new("v#{VERSION}", @dist, source_version:, changelog:)
  end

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
    ruby_version = PublishedJourney::ROOT.join(".ruby-version").read.strip
    root.join("release.json").write(JSON.generate(name: "opsd", version: VERSION, os:, arch:, ruby_version:, ruby_runtime: "runtime"))
    yield root if block_given?
    archive = @dist.join("#{root.basename}.tar.gz")
    assert system("tar", "-czf", archive.to_s, "-C", @dist.to_s, root.basename.to_s)
    File.write("#{archive}.sha256", "#{Digest::SHA256.file(archive).hexdigest}  #{archive.basename}\n")
    archive
  end
end
