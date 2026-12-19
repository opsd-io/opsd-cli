#!/bin/sh
# Exercise the installer against an immutable pre-metadata release in clean
# userspaces. No cloud credentials, host libraries or network enter the tests.
set -eu
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
asset=opsd_0.4.0_linux_amd64.tar.gz
curl --retry 3 -fsSL "https://github.com/opsd-io/opsd-cli/releases/download/v0.4.0/$asset" -o "$root/$asset"
echo "9e8ce2fe1096429e6702fab6b7265d8bd45fdd5b266f46dfcfe7fb437256d9b4  $root/$asset" | sha256sum -c -
tar -C "$root" -xzf "$root/$asset"
test "$(ruby scripts/release/linux_glibc.rb "$root/${asset%.tar.gz}/runtime")" = 2.38
cp scripts/install.sh "$root/"
for release in bookworm trixie; do
  docker run --rm --network none -v "$root:/input:ro" "debian:$release-slim" sh -ec '
    getconf GNU_LIBC_VERSION
    mkdir -p "$HOME/opsd/shell/bash"
    echo original > "$HOME/opsd/shell/bash/init.sh"
    echo existing > "$HOME/.bashrc"
    if [ "$1" = bookworm ]; then
      if sh /input/install.sh --archive "/input/$2" --shell bash >install.log 2>&1; then exit 1; fi
      grep "requires glibc 2.38 or newer" install.log
      grep "Detected glibc 2.36" install.log
      test "$(cat "$HOME/opsd/shell/bash/init.sh")" = original
      test "$(cat "$HOME/.bashrc")" = existing
      test "$(ls "$HOME/opsd")" = shell
    else
      sh /input/install.sh --archive "/input/$2" --no-shell-setup
      version=$("$HOME"/opsd/install.*/opsd_*/bin/opsd version)
      echo "OPSd $version"
      test "$version" = 0.4.0
    fi
  ' sh "$release" "$asset"
done
