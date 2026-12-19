# Exit Pack

`opsd export exit-pack` packages a rendered OPSd handoff into a portable archive.

The goal is to let a client continue operating the rendered OpenTofu stack
without relying on an OPSd service or runtime.

## What It Contains

The export includes the following rendered files and generated handoff notes.

- The manifest and lock, `opsd.manifest.yaml` and `opsd.lock.yaml`
- The foundation, `main.tf`, `variables.tf`, `outputs.tf` and `opsd.auto.tfvars`
- `README.md`, `scenario.json` and `tofu.tfvars.example`
- `HANDOFF.md` and `opsd.exit-pack.json`

When present, the archive also includes `opsd.layers.yaml`, `bastion-access.md`,
the renderer's layer READMEs and generated Argo CD, Gateway, DNS, secrets-operator
and monitoring manifests, and the supported rendered charts under `platform/helm/`.
Other paths in those directories are omitted.
Symlinks are rejected for archive artifacts.

Local state, environment files, kubeconfig, extra variable files, tool caches and
local module checkouts are omitted. Remove any `digitalocean_token` assignment from
`opsd.auto.tfvars` and provide it separately via `TF_VAR_digitalocean_token`. The
export removes the placeholder that older OPSd versions generated automatically.
Review the included manifest, variables and platform YAML for values you supplied
before sharing the archive.

## Metadata

The archive metadata captures:

- the OPSd CLI version used to build the archive
- the manifest API version and environment identity
- the pinned provider-module release information from `opsd.lock.yaml`
- the list of packaged artifacts and their sizes

The metadata file is stored at `exit-pack/opsd.exit-pack.json` inside the
archive.

## Reproducibility

The export is deterministic for the same rendered input.

That means the archive can be recreated from the same rendered directory and
should produce the same content ordering and timestamps.

## Recreate The Bundle

From the [Quickstart](./getting-started/quickstart.md) workspace, use
`two-nodes` for the two-worker demo or `live` for the original one-worker
render. If you already exported the demo, keep the archive and continue
with extraction.

```bash
opsd export exit-pack two-nodes --output handoff.tar.gz
```

For a different project, replace `./rendered` with your own render directory
and choose a new output file:

```bash
opsd export exit-pack ./rendered --output ./exit-pack.tar.gz
```

The archive's `main.tf` uses the provider module repository and full commit from
`opsd.lock.yaml`. This applies to standard renders and to platform renders that
use synchronized modules. The source render is left intact. Module downloads
require Git and access to the locked repository. OpenTofu also needs access to its
provider registry or an existing provider mirror.

Before creating an archive, OPSd compares the provider, repository, version
and full commit in the rendered manifest and lock. Each module in `main.tf`
must use a matching Git source or a local path to the locked provider.
If any check fails, review the original manifest and lock, restore the intended
revision and render into a fresh directory. Export leaves the render intact.

## New preview only

This may select newer providers. Keep the new lock for this preview only.

To check the demo archive on a machine with tar, Git and OpenTofu 1.11 or
newer, start in the directory containing `handoff.tar.gz`. Adjust the archive
name if you exported a different project.

```bash
handoff="$(mktemp -d)"
tar -xzf handoff.tar.gz -C "$handoff" &&
  cd "$handoff/exit-pack" &&
  tofu init -backend=false -input=false &&
  tofu validate
```

## Take over an existing environment

`opsd.lock.yaml` pins module source revisions. It does not select provider
binaries. The archive excludes `.terraform.lock.hcl`. Ask the owner for the
original provider lock from the reviewed deployment revision, separately from
the archive. Verify its digest against the deployment record, including the
provider addresses, versions and checksums for your platform. Use the same
engine and version as the original deployment. Do not switch registries.

Start in a **fresh** extracted `exit-pack` directory, without a preview lock
or cache. Set `PROVIDER_LOCK` to the absolute path of that verified file and
choose `tofu` or `terraform` to match the deployment. No OPSd installation is
required.

```bash
engine=tofu
test -s "$PROVIDER_LOCK" &&
  test ! -e .terraform.lock.hcl &&
  cp "$PROVIDER_LOCK" .terraform.lock.hcl &&
  "$engine" init -backend=false -input=false -lockfile=readonly &&
  cmp "$PROVIDER_LOCK" .terraform.lock.hcl &&
  "$engine" validate
```

Stop on any error, missing provider, checksum mismatch or unverifiable lock.
Compare the installed selections with the approved lock. Do not regenerate
the lock or use `-upgrade` to work around a failure.

Only with the owner's approval, restore the original backend configuration
and supply credentials separately. Verify the account, backend, state key
and workspace against the deployment record. Initialize with
`init -input=false -lockfile=readonly` and select the existing workspace.
Check `workspace show` and compare `state list` and resource IDs with the
owner's inventory. Stop if state is empty, unexpected or unverifiable. Never
create a workspace or migrate state to bypass a mismatch.

With state locking enabled and the original inputs, require
`plan -input=false -detailed-exitcode` to exit **0** (no changes).
Stop on 1 (error) or 2 (changes) and reconcile with the owner before
proceeding. Keep state, plans and credentials private.
