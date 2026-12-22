# Development Setup

Use this guide to run the CLI from a source checkout, generate a DigitalOcean
Kubernetes stack and choose checks for your change. For an installed release,
follow [Setup](../how-to/setup.md).

## Get the source and select Ruby

On macOS or Linux, open Bash in the repository root. If you need a fresh
checkout, start in the parent directory and run the following commands.

```bash
git clone https://github.com/opsd-io/opsd-cli.git && cd opsd-cli && pwd
```

Use Git and MRI Ruby matching [`.ruby-version`](https://github.com/opsd-io/opsd-cli/blob/main/.ruby-version).
The first preview needs HTTPS access to the public DigitalOcean modules
repository. It needs no cloud account, cluster, Terraform or OpenTofu.

For example, with rbenv and ruby-build installed and the shims on your PATH,
run these commands from the repository root. The first command installs the
selected Ruby if missing. With another version manager, select the same
version and check `ruby -v`.

```bash
rbenv install -s "$(cat .ruby-version)"
RBENV_VERSION="$(cat .ruby-version)"
export RBENV_VERSION
ruby -v
```

## Render from an empty workspace

Paste the whole block into Bash. It uses this checkout's launcher and keeps
the selected Ruby even after changing directories. The subshell isolates
the workspace and environment overrides from your shell. The two lines
piped into profile creation supply the provider and region. Selecting the
profile lets `list blueprints` find the provider catalog.

In automation, send the provider and an explicit region on separate lines.
Remove the old token line. For compatibility, an explicit provider followed
by a blank line waits for the region or end of input. Close the pipe to use
the default in that case. Two blank lines select both defaults immediately.
Interactive use still asks only for the provider and region.

```bash
(
  set -eu
  ruby -e 'abort "Check .ruby-version" unless RUBY_ENGINE == "ruby" && RUBY_VERSION == File.read(".ruby-version").strip'
  opsd="$PWD/bin/opsd"
  RUBY_BIN="$(ruby -rrbconfig -e 'print RbConfig.ruby')"
  export RUBY_BIN
  unset OPSD_APP_ROOT OPSD_PROFILE OPSD_MODULES_OFFLINE OPSD_MODULES_DIGITALOCEAN_REPO
  unset DIGITALOCEAN_TOKEN TF_VAR_digitalocean_token
  export OPSD_MODULES_DIGITALOCEAN_REF=v0.3.0
  OPSD_WORKSPACE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/opsd-dev.XXXXXXXX")"
  export OPSD_WORKSPACE_ROOT
  cd "$OPSD_WORKSPACE_ROOT"
  printf 'Workspace: %s\n' "$PWD"

  "$opsd" version
  printf 'digitalocean\nfra1\n' | "$opsd" config profile create dev
  "$opsd" config profile use dev
  "$opsd" config profile current
  "$opsd" list blueprints
  "$opsd" init blueprint kubernetes-foundation demo.yaml --variant kubernetes
  "$opsd" validate manifest demo.yaml
  "$opsd" render manifest demo.yaml --output live
  "$opsd" diff live --manifest demo.yaml
)
```

Expect `Current profile: dev`, a listing containing `kubernetes-foundation`,
`Manifest is valid: demo.yaml`, `Rendered stack: live` and finally `No changes`.
The deployment example printed after profile creation is optional. Stop
after the diff. No resources have been provisioned.

The printed workspace path contains the profile in `.opsd/config`, cached
modules, `demo.yaml` and `live/`. Inspect `live/main.tf`, `live/opsd.auto.tfvars`
and the provider version and commit in `live/opsd.lock.yaml`. Delete only that
temporary workspace when finished. The shell returns to the checkout.

If you see `No profile selected`, create and select the profile in the same
workspace as the catalog commands. An exported `OPSD_PROFILE` takes precedence
over the saved profile. If the catalog download fails, check Git access to
the [pinned provider release](https://github.com/opsd-io/modules-digitalocean/tree/v0.3.0).

## Check your environment

From the repository root, choose the check for the suite you plan to run.
For example, before the integration tests with real tools, run

```bash
ruby scripts/ci/check_setup.rb platform
```

| Argument | Local requirements |
| --- | --- |
| `unit` (default) | MRI from `.ruby-version`, Git, Bash and Minitest. No Python, Ruby OpenSSL or infrastructure tools required. |
| `mcp` | MRI, Git, Ruby JSON and YAML, uv and a locally available Python satisfying `test/mcp/pyproject.toml`. |
| `platform` | MCP prerequisites, Ruby OpenSSL, and the Terraform, OpenTofu (`tofu`), Helm and kubeconform versions in `.tool-versions`. |
| `package` | Platform prerequisites, tar and the native tools listed under [Build a local bundle](#build-a-local-bundle). |

Exit code `0` means the selected checks passed, `1` means a prerequisite
or repository setting failed, and `2` means invalid arguments. Use
`ruby scripts/ci/check_setup.rb --help` for usage. The check runs local
probes with offline Python discovery. It installs nothing and leaves host
configuration unchanged. Registry connectivity, cloud access and successful
relocation of a bundle require separate verification.

The real-tools runner checks `platform` before starting the integration
suite. The portable build checks `package` before replacing build output.
Both stop on a failed check. In GitHub Actions, a separate preparation
step makes the Python version selected by setup-uv available in the
runner's temporary directory before the offline check. Local runs skip
this preparation.

The source MCP checks honor `RUBY_BIN` and
the build honors `OPSD_RUBY_BIN`. A source MCP server receives a limited
environment, so its Ruby must find its libraries without an interactive
shell's `RUBYLIB`.

If Ruby OpenSSL fails, check `ruby --disable-gems -ropenssl -e 'puts OpenSSL::OPENSSL_VERSION'`
with the same interpreter. Restore its linked libraries or rebuild the
selected Ruby with OpenSSL support. If Python discovery fails, make the
required Python available to uv and retry. The checker disables automatic
Python downloads.

## Choose local checks

Run commands from the repository root. Start with the narrowest applicable
test. Run the Ruby suite or its coverage driver before submitting CLI changes.

| Check | Command | Prerequisites and result |
| --- | --- | --- |
| This guide | `ruby -Ilib:test test/synchronized_init_test.rb -n /development_setup/` | Bash, Git and Ruby. Uses a local tagged fixture and an empty temporary home. |
| Ruby suite | `sh scripts/ci/run_unit_cli_tests.sh` | Ruby with Minitest, Bash, Git and standard Unix utilities. Some tests skip if Terraform, OpenTofu or kubeconform is absent. |
| [Ruby lint](#check-ruby-code-with-rubocop) | `sh scripts/ci/run_rubocop.sh` | Pinned MRI, Bundler 2.6.9, OpenSSL and build tools for native gems. The first run downloads locked gems from RubyGems. |
| Ruby coverage | `ruby scripts/ci/run_cli_coverage.rb` | Same suite, exact MRI version. Read `.tmp/cli-coverage/summary.md` and `coverage.json`. |
| MCP protocol | `sh scripts/ci/run_mcp_protocol_tests.sh` | Ruby, Git, Python 3.11 and uv. The first run may download locked SDK dependencies. |
| MCP with real tools | `sh scripts/ci/run_mcp_real_tools_tests.sh` | MCP prerequisites, working Ruby OpenSSL, Terraform, OpenTofu, Helm, kubeconform and network access to repositories, registries and schemas. |
| Published Quickstart | `ruby scripts/ci/quickstart_smoke.rb` | Ruby, Bash, Git, curl, tar, a SHA-256 tool, OpenTofu and network access. Downloads the published CLI and checks the exported stack. |
| Full Quickstart | `ruby scripts/ci/quickstart_smoke.rb --platform` | Also install Terraform, Helm and kubeconform. Includes online preparation and offline platform validation. |

Use the versions in [`.tool-versions`](https://github.com/opsd-io/opsd-cli/blob/main/.tool-versions) to match CI.
The [MCP workflow](https://github.com/opsd-io/opsd-cli/blob/main/.github/workflows/opsd-mcp-protocol.yml) pins Python
and uv for CI. Locally, uv must support offline interpreter discovery and
the locked MCP project.

See the [CI checklist](https://github.com/opsd-io/opsd-cli/blob/main/docs/internal/ci-coverage-checklist.md) for workflow
triggers and [MCP qualification](https://github.com/opsd-io/opsd-cli/blob/main/docs/reference/mcp-server.md#protocol-qualification)
for the SDK and bundle checks. The [Quickstart workflow](https://github.com/opsd-io/opsd-cli/blob/main/.github/workflows/opsd-quickstart.yml)
runs the full published example on selected documentation and installer changes.

## Check Ruby code with RuboCop

From the repository root, run the same check as the
[Ruby lint workflow](https://github.com/opsd-io/opsd-cli/blob/main/.github/workflows/opsd-ruby-lint.yml).

```bash
sh scripts/ci/run_rubocop.sh
```

Use the Ruby in `.ruby-version` and its bundled Bundler 2.6.9. The script
installs RuboCop 1.93.0 and the dependencies locked in
`ci/rubocop/Gemfile.lock` under `.tmp/rubocop/` in frozen mode. The normal
CLI, Ruby tests and portable build run without this step. Keep lint gems
out of the Ruby installation because packaging copies the Ruby prefix.

`.rubocop.yml` enables `Lint` checks for common mistakes and limits cyclomatic
complexity to 10 for new methods. The check covers `lib/**/*.rb`, including
the CLI and MCP implementation. Tests and build scripts have separate
responsibilities and are outside this first pass. Layout and style rules
are off to keep formatting changes separate.

A failure identifies the file, line, column and rule. Fix the reported code
and rerun the command. For example, move unreachable code before a return
or split a method with too many decision paths.

`ci/rubocop/baseline.yml` records existing complexity limits by file and
method. It also lists individual warnings by file, rule and source text.
Each exception applies once, so moving a method within a file is safe and
new findings in that file still fail. Lower a limit when the score improves.
Remove the entry when the method meets the default limit or a warning is
resolved. Review baseline changes alongside the code instead of regenerating
exceptions for new violations.

Run `sh scripts/ci/run_rubocop.sh --self-test` to exercise the baseline
against temporary Ruby examples. When updating RuboCop, change the pin in
`ci/rubocop/Gemfile`, update its lockfile with checksums and run both checks
to verify diagnostics and review changes to the enabled rules.

## Find the code for a change

Read the [architecture decisions](https://github.com/opsd-io/opsd-cli/blob/main/docs/internal/architecture-decisions.md)
and [internal notes](https://github.com/opsd-io/opsd-cli/blob/main/docs/internal/index.md) for design context.

| Change | Implementation | Tests and documentation |
| --- | --- | --- |
| CLI command | [Command definitions](https://github.com/opsd-io/opsd-cli/blob/main/lib/opsd/commands.rb), [dispatcher](https://github.com/opsd-io/opsd-cli/blob/main/lib/opsd/cli.rb) and the relevant handler in `lib/opsd/cli/` | Check `test/commands_test.rb`, the corresponding `test/cli_*_test.rb`, completion and any MCP exposure. Update the [command reference](../reference/commands.md). |
| Provider or blueprint | Provider-owned blueprints and profiles live in [modules-digitalocean](https://github.com/opsd-io/modules-digitalocean). Check [catalog resolution](https://github.com/opsd-io/opsd-cli/blob/main/lib/opsd/module_catalog.rb), [manifest construction](https://github.com/opsd-io/opsd-cli/blob/main/lib/opsd/blueprint_manifest.rb) and CLI-owned [templates](https://github.com/opsd-io/opsd-cli/tree/main/composer/digitalocean/templates). | Exercise `test/pinned_provider_catalog_test.rb`, `test/blueprint_manifest_test.rb` and `test/synchronized_init_test.rb`. Update the [manifest reference](https://github.com/opsd-io/opsd-cli/blob/main/docs/manifest.md) and affected examples. |

Follow [Contributing](https://github.com/opsd-io/opsd-cli/blob/main/CONTRIBUTING.md) for coverage methodology, commit
format and pull requests.

## Build a local bundle

Use a relocatable installation of the pinned Ruby, tar and all real-tool
MCP prerequisites. On Linux provide `ldd` and `readelf` (binutils). On macOS
provide `otool`, `install_name_tool` and `codesign`. The build qualifies the
extracted archive with the SDK and real tools before printing its path.
Run this from the checkout to unpack into a fresh directory.

```bash
(
  set -eu
  bundle="$(sh scripts/release/build_portable_bundle.sh)"
  destination="$(mktemp -d)"
  tar -xzf "$bundle" -C "$destination"
  "$destination/$(basename "$bundle" .tar.gz)/bin/opsd" version
)
```

The extracted launcher uses its own Ruby under `runtime/`. See
[packaging](../release/packaging.md) for release platforms and artifacts.
