#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
APP_ROOT="$(CDPATH= cd -- "${SCRIPT_DIR}/../.." && pwd)"
OUTPUT_DIR="${OUTPUT_DIR:-${APP_ROOT}/dist}"
VERSION="${OPSD_RELEASE_VERSION:-$("${RUBY_BIN:-ruby}" --disable-gems -I"${APP_ROOT}/lib" -ropsd/version -e 'puts OPSd::VERSION')}"

SNAPSHOT_ROOT="${OUTPUT_DIR}/opsd_${VERSION}_docs"
ARCHIVE_PATH="${SNAPSHOT_ROOT}.tar.gz"

rm -rf "${SNAPSHOT_ROOT}" "${ARCHIVE_PATH}"
mkdir -p "${SNAPSHOT_ROOT}"

# Include the public documentation tree and compatibility links. The site reads
# the Ruby sources as data to generate command help without executing the CLI.
mkdir -p "${SNAPSHOT_ROOT}/docs" "${SNAPSHOT_ROOT}/lib/opsd"
# Keep the website diagrams tied to the same starter manifests as the CLI.
mkdir -p "${SNAPSHOT_ROOT}/examples/applications"
cp "${APP_ROOT}"/examples/applications/*.yaml "${SNAPSHOT_ROOT}/examples/applications/"
for item in index.md INSTALL.md QUICKSTART.md website.json contract.yaml manifest.md exit-pack.md \
  getting-started tutorials how-to concepts reference contributing release
do
  cp -R "${APP_ROOT}/docs/$item" "${SNAPSHOT_ROOT}/docs/"
done
for file in cli.rb commands.rb version.rb; do
  cp "${APP_ROOT}/lib/opsd/$file" "${SNAPSHOT_ROOT}/lib/opsd/"
done

for file in README.md SUPPORT.md CONTRIBUTING.md SECURITY.md RELEASE.md CHANGELOG.md; do
  if [ -f "${APP_ROOT}/${file}" ]; then
    cp "${APP_ROOT}/${file}" "${SNAPSHOT_ROOT}/${file}"
  fi
done

"${RUBY_BIN:-ruby}" --disable-gems "${SCRIPT_DIR}/version_guides.rb" "${SNAPSHOT_ROOT}" "${VERSION}"

cat > "${SNAPSHOT_ROOT}/release.json" <<EOF
{
  "name": "opsd-cli-docs",
  "version": "${VERSION}"
}
EOF

tar -C "${OUTPUT_DIR}" -czf "${ARCHIVE_PATH}" "$(basename "${SNAPSHOT_ROOT}")"

echo "${ARCHIVE_PATH}"
