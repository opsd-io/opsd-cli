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

The online command above caches Terraform and OpenTofu providers and versioned
built-in Kubernetes schemas under `.opsd/cache`. OPSd rebuilds custom resource
schemas from the served CRDs in the rendered Helm charts. Repeat the check in
the same workspace after synchronizing the modules and warming the caches.

```bash
opsd validate manifest "$OPSD_WORKSPACE_ROOT/platform-demo.yaml" --platform --offline
```

**Optional Gateway check.** CLI 0.3.0 is expected to fail this specific
offline check. For a separate public HTTPS check, copy `platform-demo.yaml` to
`gateway-demo.yaml`. Add `cluster_subnet: 10.240.0.0/16` and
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

Check the `Skipped` count even when the command succeeds. With Kubernetes
schemas `1.33.0`, DigitalOcean modules `v0.3.0`, Kubernetes modules `e94e9f1`
and kubeconform `0.7.0`, the counts depend on whether the workspace
distinguishes uppercase and lowercase filenames.
CLI 0.3.0 writes chart schemas such as `Application-argoproj.io-v1alpha1.json`.
Kubeconform looks for `application-argoproj.io-v1alpha1.json`. On a case-sensitive
filesystem, the command can succeed while skipping the resources that use these
schemas, even with a warm cache.

| CLI 0.3.0 workspace | Basic GitOps, online and offline | Public HTTPS, online |
| --- | --- | --- |
| Case-sensitive (typical Linux) | 57 valid, 14 skipped | 101 valid, 24 skipped |
| Case-insensitive (default macOS) | 68 valid, 3 skipped | 115 valid, 10 skipped |

Both examples skip three Argo CD CRD definitions. HTTPS also skips six
cert-manager CRD definitions and the Gateway. On a case-sensitive filesystem,
the basic example skips 6 Applications and 5 AppProjects in addition. HTTPS
skips 7 Applications, 5 AppProjects, a Certificate and a ClusterIssuer in addition.

**Public HTTPS fails offline on CLI 0.3.0 in both cases.** Repeating the
online run cannot supply the missing `gateway.networking.k8s.io/v1 Gateway`
schema. Before relying on these checks, use a build with lowercase chart
schema filenames and the bundled Gateway API v1.3.0 schema. With those fixes
the basic example has 68 valid and 3 skipped resources, and HTTPS has 116
valid and 9 skipped in both modes. This checks resource structure only.
Cluster admission and controller behavior require a live test.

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
