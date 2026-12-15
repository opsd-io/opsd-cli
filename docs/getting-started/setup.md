# Setup

This page is the canonical setup path for configuring OPSd locally.

If you only need the shortest path from install to render, use
[Quickstart](./quickstart.md). If you are packaging OPSd or using a relocatable
bundle, use [Release Packaging](../release/packaging.md).

## 1. Install OPSd

Install OPSd using one of the documented paths:

- [Install](./install.md)
- [Development Setup](./development-setup.md)
- [Release Packaging](../release/packaging.md)

For local development, activate Ruby `3.4.10` in the checkout and retain its
absolute path when launching from other directories:

```bash
export RUBY_BIN="$(ruby -rrbconfig -e 'print RbConfig.ruby')"
```

Skip this command for a portable bundle: it includes and selects its own Ruby.

## 2. Create Or Select A Profile

OPSd stores configuration in named profiles. Select the workspace first so the
profile is created in the same place that MCP and later CLI operations use:

```bash
export OPSD_WORKSPACE_ROOT=/absolute/path/to/workspace
mkdir -p "$OPSD_WORKSPACE_ROOT"
export OPSD_APP_ROOT="$PWD"
bin/opsd config profile create work
bin/opsd config profile use work
bin/opsd config profile current
```

Run these commands from the checkout or extracted bundle directory. The portable
bundle selects its embedded Ruby automatically. Use the CLI's default
DigitalOcean module selection for this walkthrough.
For this cloud-free check, accept `digitalocean`/`fra1` and leave the API token
blank. No cloud credentials are needed for validation or rendering.

The current profile tells OPSd which provider and connection details to use for
CLI discovery and workspace-aware flows.

## 3. Point OPSd At Your Workspace

When you work against a repository checkout or another workspace, set the
workspace root explicitly:

```bash
OPSD_WORKSPACE_ROOT=/path/to/workspace bin/opsd list blueprints
OPSD_WORKSPACE_ROOT=/path/to/workspace bin/opsd config profile current
```

The workspace is where OPSd materializes its managed modules. Keep client-owned
modules under `modules/custom/`.

## 4. Verify The Result

After creating a profile and pointing at the workspace, verify the active
context:

```bash
bin/opsd config profile show work
bin/opsd config profile current
```

Then continue with discovery and workflow commands:

```bash
OPSD_PROFILE=work bin/opsd list blueprints
OPSD_PROFILE=work bin/opsd describe blueprint kubernetes-foundation
OPSD_PROFILE=work bin/opsd init blueprint kubernetes-foundation "$OPSD_WORKSPACE_ROOT/demo.yaml" --variant kubernetes
OPSD_PROFILE=work bin/opsd validate manifest "$OPSD_WORKSPACE_ROOT/demo.yaml"
OPSD_PROFILE=work bin/opsd render manifest "$OPSD_WORKSPACE_ROOT/demo.yaml" --output "$OPSD_WORKSPACE_ROOT/live"
```

To render and qualify the Kubernetes platform path, synchronize the pinned
module sources first. The initialized blueprint contains placeholder GitOps
input; configure its repository URL, revision and environment path before
using Argo CD. For a reproducible cloud-free platform check, use the shipped
example and a separate output directory.

Git, Helm, Terraform, OpenTofu and kubeconform must be available in `PATH`;
when using version managers outside the checkout, include their actual binary
directories rather than relying on project-local shim selection:

```bash
cp "$OPSD_APP_ROOT/examples/kubernetes-environment.yaml" "$OPSD_WORKSPACE_ROOT/platform-demo.yaml"
```

In `platform-demo.yaml`, set `spec.compute_groups[0].config.kubernetes_version`
to a concrete version before platform validation. This walkthrough was tested
with `1.33.0-do.0` (Kubernetes schemas `1.33.0`); the example's `latest` placeholder
cannot select a versioned schema. For actual infrastructure, select a version
supported by your provider.

```bash
OPSD_PROFILE=work bin/opsd modules sync "$OPSD_WORKSPACE_ROOT/platform-demo.yaml"
OPSD_PROFILE=work bin/opsd render manifest "$OPSD_WORKSPACE_ROOT/platform-demo.yaml" --output "$OPSD_WORKSPACE_ROOT/platform" --include-platform
OPSD_PROFILE=work bin/opsd validate manifest "$OPSD_WORKSPACE_ROOT/platform-demo.yaml" --platform
```

CLI relative paths resolve from the current directory, while MCP tool paths
resolve from the selected workspace. The absolute paths above work in either
context.

### Check offline validation coverage

The online command above caches Terraform and OpenTofu providers and versioned
built-in Kubernetes schemas under `.opsd/cache`. OPSd rebuilds custom resource
schemas from the served CRDs in the rendered Helm charts. Repeat the check in
the same workspace after synchronizing the modules and warming the caches.

```bash
OPSD_PROFILE=work bin/opsd validate manifest "$OPSD_WORKSPACE_ROOT/platform-demo.yaml" --platform --offline
```

For a separate public HTTPS check, copy `platform-demo.yaml` to
`gateway-demo.yaml`. Add `cluster_subnet: 10.240.0.0/16` and
`service_subnet: 10.241.0.0/19` under `spec.compute_groups[0].config`.
Merge the following into `spec.layers.infrastructure.components` for this
local example. No DNS token or cloud account is needed.

```yaml
gateway-api:
  enabled: true
  values:
    acme:
      email: ops@example.com
      server: staging
    public:
      enabled: true
      hostname: app.example.com
      tls_secret_name: app-example-com-tls
```

```bash
OPSD_PROFILE=work bin/opsd modules sync "$OPSD_WORKSPACE_ROOT/gateway-demo.yaml"
OPSD_PROFILE=work bin/opsd validate manifest "$OPSD_WORKSPACE_ROOT/gateway-demo.yaml" --platform
OPSD_PROFILE=work bin/opsd validate manifest "$OPSD_WORKSPACE_ROOT/gateway-demo.yaml" --platform --offline
```

Check the `Skipped` count even when the command succeeds. With Kubernetes
schemas `1.33.0`, DigitalOcean modules `v0.3.0`, Kubernetes modules `e94e9f1`
and kubeconform `0.7.0`, the observed results were:

| Local example | Released CLI 0.3.0 | Checkout with bundled Gateway schema |
| --- | --- | --- |
| Basic GitOps | 68 valid, 3 skipped in both modes | 68 valid, 3 skipped in both modes |
| Public HTTPS | 115 valid, 10 skipped online. Offline fails on Gateway. | 116 valid, 9 skipped in both modes |

The three Argo CD CRD definitions and, for HTTPS, six cert-manager definitions
supply schemas for their instances. Kubeconform skips the definitions themselves.
CLI 0.3.0 also skips the Gateway online. Repeating the online run cannot supply
that missing schema. Use a build with the bundled Gateway API v1.3.0 schema to
check `gateway.networking.k8s.io/v1 Gateway` offline. This checks resource
structure only. Cluster admission and controller behavior require a live test.

If a provider or built-in schema is missing, repeat online with the same
manifest and workspace. For other missing custom schemas, check the API version
and kind in the error against the CRDs served by the enabled charts.

## 5. Connect Through MCP

Follow [Use OPSd Through MCP](./mcp-setup.md) for separate checkout and portable
bundle instructions, CLI checks, and a complete terminal-only MCP example.

Check the [host compatibility matrix](../reference/mcp-hosts.md#verified-compatibility)
before registering a server. OPSd requires MCP `2026-07-28` per-request metadata;
a host that only supports the earlier initialization handshake cannot connect.
The tested Codex CLI version is currently incompatible, and unverified GUI
examples must not be treated as verified setup paths.

Generate the entry from the checkout or bundle you intend to use:

```bash
bin/opsd-mcp config --workspace-root "$OPSD_WORKSPACE_ROOT"
```

Keep the generated absolute launcher, app/workspace roots, and `RUBY_BIN`.
GUI tools may additionally need an explicit `PATH`. Follow
[MCP Host Configuration](../reference/mcp-hosts.md) for registration references,
connection checks that validate and create real files, confirmation behavior,
and troubleshooting.

## CI Coverage

The configuration flow is intentionally small and stable, so the CI strategy is
lightweight:

- command-level behavior is covered by the existing CLI test suite
- static documentation checks cover the canonical entrypoints and setup links
- if the profile workflow changes, update the docs and the tests together

The opt-in [live CLI/MCP setup test](../reference/mcp-hosts.md#reproduce-the-cli-based-setup-check)
executes the documented workflow using real public modules and charts, then
checks the generated MCP connection and resulting files. It is separate from
the fast suites and needs network access.

## Related Docs

- [Install](./install.md)
- [Quickstart](./quickstart.md)
- [Development Setup](./development-setup.md)
- [Command Reference](../reference/commands.md)
