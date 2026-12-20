#!/bin/sh
set -eu

# Read the existing metadata without checking out files from the data branch.
input="${1:?Expected a directory containing run.json, artifacts.json and report.zip}"
ref=refs/heads/cli-coverage
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/public"

remote="$(git ls-remote --heads origin "$ref")"
if [ -n "$remote" ]; then
  git fetch --no-tags origin "$ref"
  parent="$(git rev-parse FETCH_HEAD)"
  git show "$parent:report.json" > "$tmp/previous.json"
  set -- -p "$parent"
else
  set --
fi

ruby scripts/ci/coverage/publication.rb "$input" "$tmp/previous.json" "$tmp/public"
[ -f "$tmp/public/report.json" ] || exit 0

# An isolated index keeps main and the working tree out of the report history.
export GIT_INDEX_FILE="$tmp/index"
git --work-tree="$tmp/public" add -f -- README.md coverage.svg report.json
tree="$(git write-tree)"
run="$(ruby -rjson -e 'print JSON.parse(File.read(ARGV.first)).fetch("id")' "$input/run.json")"
commit="$(git commit-tree "$tree" "$@" -m "docs(ci): publish CLI coverage from run $run")"
# A competing update must fail the push rather than overwrite newer data.
git push --no-follow-tags origin "$commit:$ref"
