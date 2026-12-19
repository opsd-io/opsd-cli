# frozen_string_literal: true

require "minitest/autorun"
require_relative "../scripts/release/linux_glibc"

class LinuxGlibcTest < Minitest::Test
  def test_reads_version_needs_only
    versions = LinuxGlibc.required_versions(<<~ELF)
      Version definition section '.gnu.version_d' contains 1 entry:
        000000: Name: GLIBC_2.99
      Version needs section '.gnu.version_r' contains 1 entry:
        0x0010: Name: GLIBC_2.9  Flags: none  Version: 2
        0x0020: Name: GLIBC_2.38  Flags: none  Version: 3
        0x0030: Name: GLIBCXX_3.4.22  Flags: none  Version: 4
    ELF
    assert_equal %w[2.9 2.38], versions
  end
end
