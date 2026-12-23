# Release Packaging

OPSd CLI ships as a portable release bundle and an `asdf` plugin.

Do not confuse the release bundle with an `exit-pack`.

- The release bundle packages the OPSd CLI itself for installation and distribution.
- The exit pack packages a rendered handoff for client-owned operations without OPSd runtime access.

## Release Bundle

These examples target [CLI 0.5.0](https://github.com/opsd-io/opsd-cli/releases/tag/v0.5.0).

The Linux x86-64 archive for 0.5.0 requires glibc 2.38 or newer.
Check with `getconf GNU_LIBC_VERSION`. On older glibc or musl, use
a compatible Linux host or VM. Switching to asdf uses the same archive.

The portable installer selects the archive for your OS/architecture, verifies
the published SHA-256 checksum and checks the embedded runtime before installing:

```bash
curl -fsSL https://raw.githubusercontent.com/opsd-io/opsd-cli/v0.5.0/scripts/install.sh -o install-opsd.sh && sh install-opsd.sh --version 0.5.0
```

Open a new terminal or run the printed activation command to use OPSd and its
completion. The default
installation directory is `~/opsd`; each installation is kept separately.
No host Ruby is required. The installer adds PATH, app-root selection and
completion to the detected Bash, Zsh, or Fish configuration, preserving existing
settings. Reinstallation refreshes its setup without duplicate hooks. Use
`--shell` to select a shell explicitly or `--no-shell-setup` to skip these changes.

From a checkout, `sh scripts/install.sh --local` installs a local archive.
Use `sh scripts/install.sh --version 0.5.0` to select a specific version.
Check the [release assets](https://github.com/opsd-io/opsd-cli/releases) for
the archive and its matching `.sha256` file for your platform.
Use `--prefix` to choose another installation parent directory and `--help`
for all options. A release version alone does not establish MCP compatibility;
follow the [MCP user guide](../how-to/mcp-setup.md#b-portable-bundle)
for the currently qualified source/bundle paths.

## asdf

Add the OPSd plugin and choose a release with assets for your platform:

```bash
asdf plugin add opsd https://github.com/opsd-io/opsd-asdf.git
asdf install opsd 0.5.0
asdf set --home opsd 0.5.0
opsd version
```

## Build A Local Bundle

If you want to build the release archive locally, use the portable bundle script:

```bash
scripts/release/build_portable_bundle.sh
```

This creates a release archive under `dist/` in the form:

- `opsd_<version>_<os>_<arch>.tar.gz`

Build prerequisites are Ruby from `.ruby-version`, `uv` (`0.13.1`), Python 3.11,
Git, and the Helm/Terraform/OpenTofu/kubeconform versions in `.tool-versions`.
On macOS, the Command Line Tools must provide `otool`, `install_name_tool`, and
`codesign`; on Linux, `ldd` is required. Release runners need these tools too.
Qualification needs network access for pinned provider source and initial
provider/schema caches, but needs no cloud credentials.

## Recover Missing Release Assets

Use the [Release bundle workflow](https://github.com/opsd-io/opsd-cli/actions/workflows/opsd-release-bundle.yml)
to recover missing assets for an existing tag. For releases starting with
0.5.1, replace `X.Y.Z` with that exact release version. Enter `vX.Y.Z` for
`release-tag` and `refs/tags/vX.Y.Z` for `checkout-ref`. Keep the original
tag and previously verified assets intact. Verify the archive and checksum
for Linux amd64 and macOS arm64, then test the installer on each platform.
After both archives pass verification and publication succeeds, manual
recovery also syncs the website guides and changelog for the same tag.
GitLab skips the commit if the generated content is unchanged. If only
the website needs a retry, follow the [website recovery steps](process.md#website-release-checks).

## Bundle Qualification

The build script checks the Ruby version, copies required runtime libraries,
and qualifies the extracted archive through the same official MCP SDK/schema,
feature tests, and real platform validation used for the checkout. A failure
stops the build before an archive can be published. It verifies actual generated
files, approved/refused mutations, preserved dependency pins, and warmed-cache
offline validation from a different working directory. See
[MCP qualification](../reference/mcp-server.md#complete-workflow-and-bundle-qualification)
for standalone commands, diagnostics, and the pinned test inputs.

The bundle contains:

- `bin/opsd`
- `bin/opsd-mcp`
- `README.md` and `CONTRIBUTING.md` with the CLI coverage methodology
- repository runtime assets such as `lib/` and `composer/`
- `docs/` (including `contract.yaml`) and shipped `examples/` for MCP resources
- an embedded Ruby runtime and its required non-system native libraries under `runtime/`
- generated runtime lookup paths relative to the extracted bundle

The launcher in `bin/opsd` prefers the embedded runtime when present and falls
back to `ruby` from `PATH` during local development. Both launchers initialize
the bundled standard-library and native-library lookup paths. macOS non-system
library references are rewritten relative to their loader and ad-hoc signed;
Linux retains the host C runtime/loader and uses copied dependency libraries.
Bundles target their build OS/architecture and still require a compatible host
OS and its core system libraries. Test dependencies and qualification tools
are not added to the installed runtime.

## Exit Pack

If you already rendered a project, `opsd export exit-pack` creates a portable
handoff archive from the rendered directory.

See [Exit Pack contents](../reference/exit-pack-format.md) for the archive layout and metadata.
