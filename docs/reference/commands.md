# Command Reference

Use `opsd help <command>` for syntax in your installed version. From a source checkout, use `bin/opsd` instead of `opsd`.

In scripts, pass a nonempty file path to `verify config`, `verify plan`,
`verify lifecycle`, `validate manifest`, `render manifest` and `export exit-pack`.
A missing path or missing `--output` value returns a nonzero exit code and
writes a diagnostic to stderr. Prefix a path starting with a dash with `./`.
Use `--help` or `-h` to print usage without running the command.

## Basics

- `help` shows command-specific help and examples.
- `version` prints the CLI version.
- `completion` manages shell completion for Bash, Zsh, and Fish.
- `config` manages the active CLI configuration.

## Discovery

- `list` shows the available blueprint catalog.
- `describe` prints details for a blueprint, including its supported variants.

## Workflow

- `init` creates a starter manifest from a blueprint.
- `validate` checks a manifest without rendering infrastructure. Use `opsd validate manifest demo.yaml --platform` after `opsd modules sync demo.yaml` to check Terraform, OpenTofu, enabled Helm charts and Kubernetes resources. See [platform prerequisites and examples](../how-to/setup.md#4-render-the-optional-platform).
- `diff` compares a managed render with its local baseline. Run it before OpenTofu initialization.
- `verify` checks a manifest, plan, or lifecycle snapshot against OPSd rules.
- `render` generates the final OpenTofu handoff from a valid manifest. For a Kubernetes manifest, `--include-platform` also renders enabled Helm charts from the local, pinned chart cache.
- `modules sync <manifest>` explicitly materializes the pinned DigitalOcean and Kubernetes module repositories under `modules/`, records their immutable commits and chart digests in `opsd.lock.yaml`, and caches the pinned Helm archives. Use `--update` to intentionally resolve and replace pins; local edits to managed module trees must be resolved first.
- `bootstrap` [confirms the target context](#choose-the-bootstrap-target), waits for Ready nodes and installs the pinned Argo CD chart described by the `modules-kubernetes` module. Pass `--manifest <path>` to configure the GitOps repository from the manifest. For private HTTPS repositories, supply `OPSD_ARGOCD_REPO_USERNAME` and `OPSD_ARGOCD_REPO_PASSWORD`; for SSH repositories, supply `OPSD_ARGOCD_REPO_SSH_PRIVATE_KEY`. Credentials are applied directly to the cluster as an Argo CD repository Secret and are not written to generated files. It requires `kubectl`, Helm and Git in `PATH`, and can be rerun. The module source defaults to `main`; set `OPSD_MODULES_KUBERNETES_REF` to use another branch, tag or commit.
- `export` packages a rendered handoff into a portable exit pack.

### Choose the bootstrap target

Bootstrap changes a live cluster. Stop after rendering for the local preview.
For a deployment, use an isolated kubeconfig and check the cluster and account
against the deployment record. Remove any `HELM_KUBEAPISERVER` override.

In an interactive terminal, run `opsd bootstrap --manifest demo.yaml`.
Compare the displayed context with the reviewed target and type the name
exactly to proceed. Press Enter without a name to cancel. An incorrect
name or end of input also cancels.

For noninteractive use, pass `--context` explicitly. This includes scripts
that redirect either standard input or standard output. Set `EXPECTED_CONTEXT`
from reviewed deployment configuration. Copying the result of
`kubectl config current-context` into that variable would bypass the check.

```bash
opsd bootstrap --context "${EXPECTED_CONTEXT:?Set the reviewed Kubernetes context}" --manifest demo.yaml
```

An explicit match authorizes the operation without a prompt. A missing
noninteractive target or a mismatch stops before any cluster writes.
The CLI pins that name for readiness checks, Helm and the repository Secret.
Keep the kubeconfig and its context definitions stable during deployment.
The `--manifest` option selects repository settings and chart values.
It does not select a cluster.

### Check platform coverage

Run `--platform` online first to cache providers and built-in schemas.
Use `--platform --offline` in the same workspace. Custom resources need
a matching schema from an enabled chart or the CLI bundle. Check `Skipped`
before accepting an exit code of 0 in CI.

CLI 0.3.0 skips `gateway.networking.k8s.io/v1 Gateway` online and exits 1
offline for public HTTPS. Repeating the online check cannot fix that gap.
Case-sensitive workspaces can also skip Argo CD and cert-manager resources.
See [expected counts and recovery steps](../how-to/setup.md#check-offline-validation-coverage).

### Review a local render

After step 4 of the [Quickstart](../tutorials/quickstart.md), check the
workspace before running `tofu init` or synchronizing another manifest.

```sh
cd "$OPSD_WORKSPACE_ROOT"
opsd diff live --manifest demo.yaml
```

Expect `No changes` on a fresh managed render. `opsd diff live` compares files
against `live/.opsd-managed.json`, written when `spec.policies.managed_output`
is true. Adding `--manifest` also compares the source manifest and its
`opsd.lock.yaml`. A nested manifest without an adjacent lock uses the
[synchronized workspace lock](../manifest.md#blueprint-lookup-and-defaults).
Another sync can change that lock even when the rendered files stay the
same. This check is local and cannot detect changes in your cloud account.

If the workspace lock needs an update, render saves it before publishing
the output directory. A failed lock write leaves the previous lock intact.
If publication fails, OPSd restores the previous lock or removes the one
it just created. After fixing the error, retry with the same output path
if it is still unused. Existing output directories are never overwritten.

If another process changes the lock before rollback, OPSd leaves that edit
in place and reports the backup path when there was a previous lock.
Compare the two versions before retrying.

| Exit code | Meaning for CI |
| --- | --- |
| 0 | No changes that fail the configured policy. Extra paths are informational outside strict mode. |
| 1 | A managed file changed or disappeared, an input changed, or strict mode detected an extra path. |
| 2 | The comparison could not run. Check arguments, input files and the managed baseline. |

The Quickstart sets `spec.policies.drift_detection` to `strict`. The render
records this setting in its index. Run the CI check in a fresh render directory
before initializing it. OpenTofu initialization alone can cause exit
code 1 by adding `.terraform/` and the provider lock file `.terraform.lock.hcl`.
The current CLI groups downloaded files under `working` and labels the provider
lock as `provider-lock`. It reports symlinks individually as
`unmanaged`, including the links in `modules/protected-v1` from the pinned
DigitalOcean checkout. Inspect unexpected entries before continuing.
CLI 0.3.0 lists downloaded files individually as
`unmanaged`. Keep the provider lock separate from the OPSd module lock.

### Verify policy and compatibility

`opsd validate manifest demo.yaml` checks the manifest and its supported
configuration. Then run `opsd verify config demo.yaml`. For example, the
default DOKS starter can pass validation and still produce `OPSD-SEC-002`
about control-plane firewall settings. Warnings allow exit 0. Review them
before continuing. Blocking findings return exit 1.

| Command | Input and expected result |
| --- | --- |
| `opsd verify config demo.yaml` | Read [manifest YAML](../manifest.md) and report configuration findings, including policy warnings that can remain after validation. |
| `opsd verify plan review.json` | Inspect JSON exported from a saved OpenTofu plan with `tofu show -json review.tfplan > review.json`. Deletions and replacements block verification. Each `update` must include both `before` and `after` as JSON objects or verification fails with `OPSD-PLAN-INVALID`. Keep both files private. See [Review the exact plan](../how-to/review-changes.md#review-and-apply-the-exact-plan). |
| `opsd verify lifecycle snapshot.json` | Check a JSON object with `provider`, `provider_version`, `tofu_version` and `policy_version` against the [lifecycle contract](../contract.yaml). Review each component's compatibility and any suggested upgrade. |

#### Check the versions you actually use

Save this example as `snapshot.json`. It describes the local DOKS walkthrough.

```json
{"provider":"digitalocean","provider_version":"v0.3.0","tofu_version":"1.12.6","policy_version":"2"}
```

Run `opsd verify lifecycle snapshot.json`. With the updated contract, this
example prints `Lifecycle is compatible` and reports all three versions as
`supported`. The check reads local compatibility data. It does not contact a
provider or inspect your deployment.

For an existing environment, supply its actual values.

- Copy `provider` and `provider_version` from `provider_modules.provider` and
  `provider_modules.version` in the project's `opsd.lock.yaml`. Keep the `v`
  prefix on the module tag. This is separate from the provider plugin version.
- Copy `terraform_version` from `tofu version -json` into `tofu_version`.
  Use the full version without a `v`. A module's minimum requirement does
  not mean that every newer patch has been qualified.
- Set `policy_version` to the managed policy data version supplied by your
  operator. The walkthrough uses `2`.

| Result | Exit | Next step |
| --- | --- | --- |
| Supported | 0 | Continue the review. Run `tofu validate` separately to check configuration. |
| Deprecated | 0 | Review the warning and plan the indicated migration. Policy `1` points to `2`. |
| `OPSD-LIFECYCLE-UNKNOWN-VERSION` | 1 | Check the exact tag and tool version. If accurate, check for a release that explicitly supports them. |
| `OPSD-LIFECYCLE-UNSUPPORTED` | 1 | Review the suggested upgrade with the operator before changing the environment. |
| `OPSD-LIFECYCLE-UPGRADE-MISSING` | 1 | No migration path is recorded for this unsupported version. Request a reviewed migration plan. |

**Published CLI 0.3.0.** Its [original lifecycle table](https://github.com/opsd-io/opsd-cli/blob/v0.3.0/docs/contract.yaml)
returns exit 1 and `OPSD-LIFECYCLE-UPGRADE-MISSING` for both the module and
OpenTofu in this example, even after `tofu validate` succeeds. Use a CLI
build containing the updated contract before relying on this result. Never
change a snapshot just to make verification pass.

### Export the project

Run `opsd export exit-pack live --output handoff.tar.gz` from the workspace.
Look for `Exported exit pack: handoff.tar.gz` and the artifact list. Follow the [Exit Pack guide](../how-to/exit-pack.md)
to extract and validate the handoff. Transfer credentials and infrastructure
state separately.

## Mutations

- `add` adds a supported resource or capability to an existing manifest.
- `resize` changes the size of a supported resource.
- `scale` adjusts the instance count for a supported resource.
- `attach` links one supported resource to another.
- `detach` removes a supported link.
- `remove` removes a supported resource or capability from a manifest.

### Add a resource

`database` and `cache` require an engine before the manifest path.
`node` takes a node type in the same position. Other resources take
the manifest path immediately after the resource name. The selected
blueprint determines which operations are available.

After the [Quickstart](../tutorials/quickstart.md), stay in the
workspace containing `demo.yaml` and `live/`. Use fresh output directories
for each example. These edits only affect local copies of the manifest.
Each block adds a service, saves the result, then removes the service and
renders again. Inspect the saved manifests to compare both stages. A real
database or cache can incur additional charges if provisioned.

**PostgreSQL.** Look for `primary-db` under `spec.databases` in
`with-postgres/opsd.manifest.yaml`. The starter entry has `engine: postgres`
and `profile: db-s-1vcpu-1gb`. Check the generated module as well.

```bash
cp demo.yaml postgres.yaml
opsd add database postgres postgres.yaml --id primary-db
opsd validate manifest postgres.yaml
opsd render manifest postgres.yaml --output with-postgres
opsd remove database postgres.yaml primary-db
opsd validate manifest postgres.yaml
opsd render manifest postgres.yaml --output without-postgres
```

**Valkey.** Look for `primary-cache` under `spec.caches` in
`with-valkey/opsd.manifest.yaml`.

```bash
cp demo.yaml valkey.yaml
opsd add cache valkey valkey.yaml --id primary-cache
opsd validate manifest valkey.yaml
opsd render manifest valkey.yaml --output with-valkey
opsd remove cache valkey.yaml primary-cache
opsd validate manifest valkey.yaml
opsd render manifest valkey.yaml --output without-valkey
```

Compare each `main.tf` with `live/main.tf`. For example, `with-postgres/main.tf`
adds `module "postgres"` and `module.postgres.urn`. The copy under
`without-postgres/` should match the original. Expect the same for `valkey`.
The corresponding command on the original manifest would be
`opsd add database postgres demo.yaml --id primary-db`.

For a variant that supports a standalone VM, the typed form is
`opsd add node vm demo.yaml --id bastion --role bastion --profile s-1vcpu-1gb`.
For a variant that supports object storage, the untyped form is
`opsd add object-storage demo.yaml --id assets-main`. The 0.3.0 DOKS
variant can record these edits under `spec.nodes` and `spec.object_storage`
without generating the resources. The updated CLI rejects both on this
variant before writing. See the [DOKS operations and
compatibility guide](../manifest.md#what-you-can-change-on-digitalocean-kubernetes)
for supported changes and how to repair older manifests.

Use `opsd help add` to list resources. The current CLI also shows the exact
arguments for a resource with `opsd help add database`.

In CLI 0.3.0, `opsd add database demo.yaml` prints help and exits 0 without
changing the manifest. The current CLI reports missing arguments on stderr
and exits 1. When working with an older release, verify the expected change
before relying on the exit status.

## Configuration Profiles

Use `config profile` when you need a named local CLI profile.

- `config profile list` shows saved profiles.
- `config profile show` prints one profile.
- `config profile create` adds a new profile.
- `config profile edit` changes an existing profile.
- `config profile remove-token <profile>` removes a locally stored legacy token without revoking it at the provider.
- `config profile use` saves the workspace selection.
- `config profile current` prints the effective profile, provider and configured region.

The `create`, `edit` and `configure` commands ask only for the provider and
region. Press Enter to accept each default. Scripts should send an explicit
provider and region on two lines and omit the former token line. Never pass
a token to OPSd. After saving, the CLI prints deployment instructions.

If an older profile contains a token, run `opsd config profile remove-token work`
in that workspace, substituting your profile name. This preserves the saved
selection and removes the local value. Revoke exposed credentials separately
at the provider. See [Protect local profiles](../how-to/setup.md#protect-local-profiles)
for deployment and migration steps.

A nonempty `OPSD_PROFILE` takes precedence over the saved selection. While it
is set, both `use` and `current` show the effective and saved names separately.
Run `unset OPSD_PROFILE` to return to the saved selection. If the override
names a missing profile, correct it or unset it before selecting a profile.

For a new blueprint, an explicit region chosen in the wizard takes precedence
over the effective profile region. A profile without a region uses the default
`fra1`. Existing manifests keep their own `metadata.region` when you switch profiles.

When a blueprint defines wizard fields, `init blueprint ... --wizard` requires
an interactive terminal. Press Enter to accept a displayed default. Closing
input with Ctrl+D cancels the command with exit code 1, even after you have
confirmed an overwrite. Invalid answers also stop the command. In either
case the destination stays untouched and you can rerun the command.

## Application starters

`opsd init application <pattern> <new-directory> [--managed-database]` creates a
fresh workspace from a bundled example. Choose `internal`, `public`,
`managed-database` (PostgreSQL), or `stateful` (development MySQL).
Only `stateful` accepts `--managed-database` to use managed MySQL.
The command refuses an existing destination. It writes no credentials and
does not connect to a cluster. See [Start with an application](../tutorials/application-patterns.md).

## Completion Installation

Use `completion install` when you want the shell to keep completion current across CLI updates.

- `completion install bash`
- `completion install zsh`
- `completion install fish`
