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
Use a fresh shell with CLI 0.4.1. The examples pin the public modules
for this session. Close the shell when finished. At the prompts, accept
DigitalOcean and `fra1`. In CLI 0.4.1, leave the API token blank. This
checkout asks only for the provider and region, then shows how to supply
credentials when you run OpenTofu or Terraform.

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

Check the region before running `opsd init blueprint`. The new manifest uses
the current profile region unless you choose another in the wizard. For a
profile without a region the default is `fra1`. If `OPSD_PROFILE` is set,
`config profile use` updates the saved selection but the override stays active.
Use `unset OPSD_PROFILE` and check `opsd config profile current` again to use
the saved profile. Rendering an existing manifest uses its `metadata.region`.

### Protect local profiles

The profile wizard in this checkout asks whether to show instructions for
deployment. Press Enter for help or answer `n` to skip it. The CLI saves the
provider and region. Local generation and validation need no cloud token.

OpenTofu and Terraform use `TF_VAR_digitalocean_token` for the DigitalOcean
API token. In this checkout, the wizard prints a Bash and Zsh example.
Run it only in the initialized deployment directory after checking the
backend and workspace. Enter the token at the hidden prompt. The example
uses a subshell so the new value expires when the plan command finishes.

After rendering, see **Supply the DigitalOcean token** in `live/README.md`
for local, GitHub Actions and GitLab CI examples. The same instructions ship
in the Exit Pack. In CI, let the runner set the environment variable from a
protected secret only for the trusted deployment step. Keep the token out
of manifests, variable files, shell history and Git.

CLI 0.4.1 saved nonempty tokens in plain text in `.opsd/config`. Exclude
`.opsd/` from Git, shared archives and CI logs. This checkout ignores existing
tokens and warns about them on `show` and `edit`. After arranging credentials
for deployment, run `opsd config profile remove-token work` in a version
that lists `remove-token` under `opsd config profile --help`. This removes
only the local copy. It preserves the profile and its selection.

On Linux and macOS, the CLI restricts the workspace `.opsd` directory to
its owner (0700) and the config file to owner read/write (0600). Reading an
existing profile repairs those modes. Use a private workspace with a regular
config file. If an earlier copy or terminal log may have exposed a token,
revoke it with the provider and update your deployment secret.

## 3. Render the foundation

Skip this step if you already have `demo.yaml` and `live/` from the Quickstart.

```bash
cd "$OPSD_WORKSPACE_ROOT"
opsd init blueprint kubernetes-foundation demo.yaml --variant kubernetes
opsd validate manifest demo.yaml
opsd render manifest demo.yaml --output live
```

Check `live/opsd.lock.yaml` for CLI `0.4.1` and DigitalOcean modules
`v0.3.0` at commit `43831065adb68e6a4464da1d7686e5fb89c974ae`.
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

**Optional Gateway check.** CLI 0.4.1 includes the Gateway API v1.3.0
schema. Validate online first, then repeat offline. Copy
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

#### Expected results for CLI 0.4.1

For the pinned DigitalOcean v0.3.0 and Kubernetes `e94e9f1` examples with
Kubernetes schemas 1.33.0, kubeconform 0.7.0, Helm 4.3.0, Terraform 1.15.7
and OpenTofu 1.12.6, compare the online and warmed offline results.

| Example | Expected in both modes | Skipped |
| --- | --- | --- |
| Basic GitOps | 68 valid and 3 skipped | Argo CD CRD definitions |
| Public HTTPS | 116 valid and 9 skipped | Argo CD and cert-manager CRD definitions |

The skipped definitions still supply schemas for their instances. An
unexpected skipped kind needs investigation. Confirm admission and controller
behavior separately on the target cluster.

#### Diagnose a failed or incomplete check

| Message or result | What to do |
| --- | --- |
| `Offline validation cache is missing` or `Offline Kubernetes schema cache is missing` | Run `--platform` online with the same manifest and workspace to populate the provider or built-in schema cache. Retry offline. |
| `Offline validation schema is missing` | Read the API version and kind in the error. For a chart resource, check that an enabled chart serves that CRD version with an OpenAPI schema. |
| `gateway.networking.k8s.io/v1 Gateway` | Check the API version and the CLI installation. CLI 0.4.1 bundles this schema. |
| Exit 0 with skipped resources | Review the skipped kinds before approving a deployment. In CI, fail the check if any required resource lacks validation. |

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
validation offline. For CLI 0.4.1 the check requires the bundled Gateway
schema and the [same counts](#check-offline-validation-coverage) in both runs.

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
