#!/bin/sh
set -eu

cd "$(dirname "$0")/../.."
ruby -e '
  abort "Select MRI from .ruby-version" unless RUBY_ENGINE == "ruby" && RUBY_VERSION == File.read(".ruby-version").strip
  begin
    require "openssl"
  rescue LoadError
    abort "RuboCop needs Ruby OpenSSL. Check the selected Ruby installation in Development Setup."
  end
'

# Never install lint gems into the Ruby prefix copied into portable releases.
export BUNDLE_GEMFILE="$PWD/ci/rubocop/Gemfile"
export BUNDLE_PATH="$PWD/.tmp/rubocop"
export BUNDLE_USER_HOME="$PWD/.tmp/bundle-user"
export BUNDLE_FROZEN=true BUNDLE_IGNORE_CONFIG=true
unset RUBOCOP_OPTS
case "$*" in
  "") runner=check.rb ;;
  --self-test) runner=self_test.rb ;;
  *) echo "Usage: sh scripts/ci/run_rubocop.sh [--self-test]" >&2; exit 2 ;;
esac

bundle _2.6.9_ install --quiet
exec bundle _2.6.9_ exec ruby "ci/rubocop/$runner"
