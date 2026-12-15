# Command Reference

Use `opsd help <command>` for syntax in your installed version. From a source checkout, use `bin/opsd` instead of `opsd`.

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
- `validate` checks a manifest without rendering infrastructure. Use `validate manifest <file> --platform` to validate generated Terraform/OpenTofu, enabled pinned Helm charts, and Kubernetes resources. The first run needs network access to download provider plugins and built-in Kubernetes schemas into the workspace cache. Use `--offline` with prepared caches and the required resource schemas. See [Setup](../getting-started/setup.md) for prerequisites. In CLI 0.3.0 the online check can skip Gateway resources and a later offline check can still fail on the missing Gateway schema.
- `verify` checks a manifest, plan, or lifecycle snapshot against OPSd rules.
- `render` generates the final OpenTofu handoff from a valid manifest. For a Kubernetes manifest, `--include-platform` also renders enabled Helm charts from the local, pinned chart cache.
- `modules sync <manifest>` explicitly materializes the pinned DigitalOcean and Kubernetes module repositories under `modules/`, records their immutable commits and chart digests in `opsd.lock.yaml`, and caches the pinned Helm archives. Use `--update` to intentionally resolve and replace pins; local edits to managed module trees must be resolved first.
- `bootstrap` waits for the active Kubernetes context to be ready, then installs the pinned Argo CD chart described by the `modules-kubernetes` module. Pass `--manifest <path>` to configure the GitOps repository from the manifest. For private HTTPS repositories, supply `OPSD_ARGOCD_REPO_USERNAME` and `OPSD_ARGOCD_REPO_PASSWORD`; for SSH repositories, supply `OPSD_ARGOCD_REPO_SSH_PRIVATE_KEY`. Credentials are applied directly to the cluster as an Argo CD repository Secret and are not written to generated files. It requires `kubectl`, Helm and Git in `PATH`, and can be rerun. The module source defaults to `main`; set `OPSD_MODULES_KUBERNETES_REF` to use another branch, tag or commit.
- `export` packages a rendered handoff into a portable exit pack.

### Review a local render

After step 4 of the [Quickstart](../getting-started/quickstart.md), check the
workspace before running `tofu init` or synchronizing another manifest.

```sh
cd "$OPSD_WORKSPACE_ROOT"
opsd diff live --manifest demo.yaml
```

Expect `No changes` on a fresh managed render. `opsd diff live` compares files
against the local render index. Adding `--manifest` also compares the source
manifest and its adjacent `opsd.lock.yaml`. Another sync can change that lock
even when the rendered files stay the same. This check is local and cannot
detect changes in your cloud account.

| Exit code | Meaning for CI |
| --- | --- |
| 0 | No changes that fail the configured policy. Extra paths are informational outside strict mode. |
| 1 | A managed file changed or disappeared, an input changed, or strict mode detected an extra path. |
| 2 | The comparison could not run. Check arguments, input files and the managed baseline. |

The Quickstart uses strict mode. OpenTofu initialization alone can cause exit
code 1 by adding `.terraform/` and the provider lock file `.terraform.lock.hcl`.
The current CLI groups downloaded files under `working` and labels the provider
lock as `provider-lock`. CLI 0.3.0 lists those paths individually as
`unmanaged`. Keep the provider lock separate from the OPSd module lock.

### Verify policy and compatibility

`opsd validate manifest demo.yaml` checks the manifest and its supported
configuration. Use `verify` to review policy findings. Warnings allow success.
Blocking findings return a nonzero status.

| Command | Input and expected result |
| --- | --- |
| `opsd verify config demo.yaml` | Read [manifest YAML](../manifest.md) and report configuration findings, including policy warnings that can remain after validation. |
| `opsd verify plan review.json` | Inspect JSON exported from a saved OpenTofu plan with `tofu show -json review.tfplan > review.json`. Review the change counts and any blocking actions, such as deletion or replacement. Keep both files private. See the generated project's README for the review sequence. |
| `opsd verify lifecycle snapshot.json` | Check a JSON object with `provider`, `provider_version`, `tofu_version` and `policy_version` against the [lifecycle contract](../contract.yaml). Review each component's compatibility and any suggested upgrade. |

### Export the project

Run `opsd export exit-pack live --output exit-pack.tar.gz` from the workspace.
The CLI lists the exported files. Follow the [Exit Pack guide](../exit-pack.md)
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

For a fresh DOKS example, work on a copy of the Quickstart manifest.

```sh
cd "$OPSD_WORKSPACE_ROOT"
cp demo.yaml database-demo.yaml
opsd add database postgres database-demo.yaml --id primary-db
opsd validate manifest database-demo.yaml
opsd render manifest database-demo.yaml --output with-postgres
```

Look for `primary-db` in `spec.databases` and `module "postgres"` in
`with-postgres/main.tf`. For a manifest named `demo.yaml`, the equivalent
edit is `opsd add database postgres demo.yaml --id primary-db`.

For a variant that supports object storage, the untyped form is
`opsd add object-storage demo.yaml --id assets-main`. The 0.3.0 DOKS
variant can record this edit without generating storage resources.
The updated CLI rejects it before writing. See the [DOKS operations and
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
- `config profile use` switches the active profile.
- `config profile current` prints the active profile.

## Completion Installation

Use `completion install` when you want the shell to keep completion current across CLI updates.

- `completion install bash`
- `completion install zsh`
- `completion install fish`
