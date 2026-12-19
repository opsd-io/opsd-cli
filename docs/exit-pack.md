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

For an existing environment, reconnect its existing backend and state before any
plan or apply. Transfer state and credentials using your team's own access and
handoff process.
