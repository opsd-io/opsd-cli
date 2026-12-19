# Install OPSd

Use the portable bundle for **macOS on Apple silicon** or **Linux x86-64**.
Check the [release assets](https://github.com/opsd-io/opsd-cli/releases) for
0.4.0 and the checksum for your platform before starting. If the bundle is
not yet available, use the [published installation guide](https://opsd.io/docs/installation)
and its matching Quickstart instead. The bundle includes Ruby. You need Git and
access to public GitHub repositories for the first preview.

The Linux x86-64 bundle for 0.4.0 needs **glibc 2.38 or newer**. Run
`getconf GNU_LIBC_VERSION` before installing. On older glibc or musl,
use a compatible Linux host or VM and keep your current installation.
The asdf plugin uses the same bundle. The macOS bundle is unaffected.

## Install the release

Run this in a writable directory with curl, tar and a SHA-256 tool
(`shasum` or `sha256sum`). The installer checks the archive checksum,
installs under `~/opsd` and configures your shell's PATH and completion.

```bash
version=0.4.0
curl -fsSL "https://raw.githubusercontent.com/opsd-io/opsd-cli/v$version/scripts/install.sh" -o install-opsd.sh &&
  sh install-opsd.sh --version "$version"
```

Open a new terminal or run the activation command printed by the installer.
In Bash, for example, run `source "$HOME/opsd/shell/bash/init.sh"`.
Use Bash or Zsh for the examples below.

```bash
opsd version
```

Expect `0.4.0`. If another version appears, check `command -v opsd` and
activate the intended installation again. An extracted bundle also works
directly via its absolute `bin/opsd` path. See [Setup](./setup.md).

Continue with the [local Kubernetes preview](./quickstart.md). Leave the API
token blank. You can compare two worker counts before installing OpenTofu.

## Other ways to use OPSd

- [Install with asdf](../release/packaging.md#asdf) to manage multiple releases. It uses the same platform bundles.
- [Release Packaging](../release/packaging.md) covers custom directories and shell options.
- [Development Setup](./development-setup.md) is for contributors.
- [Use OPSd through MCP](./mcp-setup.md) after checking the CLI in your terminal.
