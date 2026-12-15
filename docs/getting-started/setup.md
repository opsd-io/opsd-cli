# Workspace setup

Use this guide to generate a foundation and, optionally, inspect the Argo CD
configuration for a GitOps repository. For a shorter route that ends with a
portable project, follow the [Quickstart](./quickstart.md).

## 1. Choose one launcher

With the [installed CLI](./install.md), run `opsd version`. The installer
sets `OPSD_APP_ROOT` to the directory containing the launcher and examples.
If you extracted a bundle yourself, run this once from its top-level directory
before moving to your project.

```bash
export OPSD_APP_ROOT="$PWD"
export PATH="$OPSD_APP_ROOT/bin:$PATH"
"$OPSD_APP_ROOT/bin/opsd" version
```

Both routes use `opsd` from any working directory. The bundle includes Ruby.
For a source checkout, follow [Development Setup](./development-setup.md)
and select Ruby 3.4.10 first.

## 2. Create a workspace before the profile

The workspace holds your files, profile selection in `.opsd/config`, caches
and synchronized modules. Keep its absolute path separate from `OPSD_APP_ROOT`.
For an existing Quickstart workspace, skip creation and return to it with
`cd "$OPSD_WORKSPACE_ROOT"`. Otherwise start fresh with Git and network access.
Use a fresh shell with CLI 0.3.0. The examples pin the public modules
for this session. Close the shell when finished. At the prompts, accept
DigitalOcean, leave the API token blank and accept `fra1`.

```bash
export OPSD_MODULES_DIGITALOCEAN_REF=v0.3.0
export OPSD_WORKSPACE_ROOT="$(mktemp -d)"
cd "$OPSD_WORKSPACE_ROOT"
opsd config profile create work
opsd config profile use work
opsd config profile current
```

Expect `Current profile: work`. If the CLI reports no selected profile, restore
the original `OPSD_WORKSPACE_ROOT` and check `opsd config profile current`.
Relative CLI paths start at your shell's current directory. MCP resolves paths
from the workspace. Keep your own modules in `modules/custom/`.

## 3. Render the foundation

Skip this step if you already have `demo.yaml` and `live/` from the Quickstart.

```bash
cd "$OPSD_WORKSPACE_ROOT"
opsd init blueprint kubernetes-foundation demo.yaml --variant kubernetes
opsd validate manifest demo.yaml
opsd render manifest demo.yaml --output live
```

Inspect `live/main.tf` and `live/opsd.auto.tfvars`. The default manifest has a
placeholder GitHub source. Layer directories may contain only README files.
For a retry use a new output name such as `live-2` or `platform-2` and inspect
that directory instead. Keep previous renders and state intact.

The local preview is complete. To take the files to another machine,
[export the project](../exit-pack.md). Continue below only to inspect the
optional GitOps platform.

## 4. Render the optional platform

Put Git, Helm, Terraform, OpenTofu and kubeconform on your PATH. Check that
`$OPSD_APP_ROOT/examples/kubernetes-environment.yaml` exists. If needed, set
`OPSD_APP_ROOT` to the absolute bundle directory containing `bin/` and `examples/`.

The shipped example sets the GitOps URL to `https://github.com/acme/platform.git`,
revision `main` and path `environments/production`. These values let you inspect
Applications locally without repository access. Use your own repository, revision
and environment path before deploying.

Replace `latest` in the copy with `1.33.0-do.0` to select Kubernetes 1.33.0
schemas for this exercise. For deployment, choose a version currently offered
by DigitalOcean for DOKS in your region and update
`spec.compute_groups[0].config.kubernetes_version` before syncing again.

```bash
export OPSD_MODULES_KUBERNETES_REF=e94e9f14df0ad14528006ba17ee2af06bc778e5d
cd "$OPSD_WORKSPACE_ROOT"
sed 's/kubernetes_version: latest/kubernetes_version: 1.33.0-do.0/' "$OPSD_APP_ROOT/examples/kubernetes-environment.yaml" > platform-demo.yaml
opsd modules sync platform-demo.yaml
opsd render manifest platform-demo.yaml --output platform --include-platform
argocd=platform/layers/00-bootstrap/argocd
grep -E 'kind:|repoURL:|targetRevision:|path:' "$argocd/root-application.yaml"
ls "$argocd/applications"
opsd validate manifest platform-demo.yaml --platform
```

The first sync downloads modules and pinned charts. Look for an `Application`
in `platform/layers/00-bootstrap/argocd/root-application.yaml` pointing to
`environments/production/layers/00-bootstrap/argocd`. Its sibling
`applications/infrastructure.yaml` points to `environments/production/layers/10-infrastructure`.
You should also see `bootstrap.yaml`, `monitoring.yaml`, `tools.yaml` and
`applications.yaml`.
No cluster has been contacted.

### Check offline validation coverage

For a clean test, start with the empty workspace in step 2. Run step 4
online first. `opsd modules sync` prepares modules and pinned Helm charts.
The first `--platform` run also caches Terraform and OpenTofu providers in
`.opsd/cache/iac` and built-in schemas for the selected Kubernetes version in
`.opsd/cache/kubeconform/builtin`. On each run, OPSd rebuilds custom resource
schemas from the served versions of CustomResourceDefinitions (CRDs) in
the rendered charts.

Repeat the basic GitOps check in the same workspace. Expect exit 0 and
the same `Valid` and `Skipped` counts as online. A skipped resource has
not passed a schema check.

```bash
opsd validate manifest "$OPSD_WORKSPACE_ROOT/platform-demo.yaml" --platform --offline
```

**Optional Gateway check.** Public HTTPS is unsupported offline in CLI 0.3.0.
The online command below exits 0 but skips the Gateway. The offline command
exits 1 even with a warm cache. To reproduce this separately, copy
`platform-demo.yaml` to `gateway-demo.yaml`. Add `cluster_subnet: 10.240.0.0/16` and
`service_subnet: 10.241.0.0/19` under `spec.compute_groups[0].config`.
Merge the following into `spec.layers.infrastructure.components` for this
local example. No DNS token or cloud account is needed.

<!--email_off-->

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

<!--/email_off-->

```bash
opsd modules sync "$OPSD_WORKSPACE_ROOT/gateway-demo.yaml"
opsd validate manifest "$OPSD_WORKSPACE_ROOT/gateway-demo.yaml" --platform
opsd validate manifest "$OPSD_WORKSPACE_ROOT/gateway-demo.yaml" --platform --offline
```

#### Expected results for CLI 0.3.0

These counts apply to the pinned examples above with DigitalOcean modules
`v0.3.0`, Kubernetes modules `e94e9f1`, Kubernetes schemas `1.33.0`,
kubeconform `0.7.0`, Helm `4.3.0`, Terraform `1.15.7` and OpenTofu `1.12.6`.
The workspace filesystem determines which row applies.

| CLI 0.3.0 workspace | Basic GitOps, online and offline | Public HTTPS, online |
| --- | --- | --- |
| Case-sensitive (typical Linux) | 57 valid, 14 skipped | 101 valid, 24 skipped |
| Case-insensitive (default macOS) | 68 valid, 3 skipped | 115 valid, 10 skipped |

Both examples skip three Argo CD CRD definitions. HTTPS also skips six
cert-manager CRD definitions and the Gateway. The CRDs supply schemas for
instances even when kubeconform skips the definitions themselves.

CLI 0.3.0 writes `Application-argoproj.io-v1alpha1.json` while kubeconform
looks for `application-argoproj.io-v1alpha1.json`. On a case-sensitive
filesystem this also skips 6 Applications and 5 AppProjects for basic GitOps.
For HTTPS the extra skips are 7 Applications, 5 AppProjects, 1 Certificate
and 1 ClusterIssuer.

#### Diagnose a failed or incomplete check

| Message or result | What to do |
| --- | --- |
| `Offline validation cache is missing` or `Offline Kubernetes schema cache is missing` | Run `--platform` online with the same manifest and workspace to populate the provider or built-in schema cache. Retry offline. |
| `Offline validation schema is missing` | Read the API version and kind in the error. For a chart resource, check that an enabled chart serves that CRD version with an OpenAPI schema. |
| `gateway.networking.k8s.io/v1 Gateway` | DOKS provides this resource separately. Another online run cannot supply its schema in CLI 0.3.0. |
| Exit 0 with skipped resources | Review the skipped kinds before approving a deployment. In CI, fail the check if any required resource lacks validation. |

For a local check that covers Gateway, use a build containing the
[validator fixes](https://github.com/opsd-io/opsd-cli/blob/86e04b701f27dadd769613a85a45225d2bb3051e/lib/opsd/platform_validator.rb).
This source revision uses lowercase chart schema filenames and bundles
the Gateway API v1.3.0 schema. With these fixes, expect 68 valid and 3 skipped
for basic GitOps and 116 valid and 9 skipped for HTTPS in both modes. Only
the CRD definitions remain skipped. Schema checks cannot confirm cluster
admission or controller behavior.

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
opsd-mcp config --workspace-root "$OPSD_WORKSPACE_ROOT"
```

Keep the generated absolute launcher, app/workspace roots, and `RUBY_BIN`.
GUI tools may additionally need an explicit `PATH`. Follow
[MCP Host Configuration](../reference/mcp-hosts.md) for registration references,
connection checks that validate and create real files, confirmation behavior,
and troubleshooting.

## CI Coverage

The published CLI check runs the local preview and Exit Pack handoff in a
fresh workspace. It checks the platform with empty caches, then repeats the
validation offline. It also checks the documented Gateway failure on 0.3.0.

When changing the setup guide, keep these checks in sync.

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
