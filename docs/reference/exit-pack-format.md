# Exit Pack contents and metadata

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

New exports include identity fields and a SHA-256 digest of the exact
`opsd.manifest.yaml` bytes in the pack:

```json
{
  "manifest": {
    "apiVersion": "opsd.io/v2alpha1",
    "kind": "Environment",
    "provider": "digitalocean",
    "blueprint": "kubernetes-foundation",
    "variant": "kubernetes",
    "name": "acme-prod",
    "environment": "production",
    "region": "fra1",
    "sha256": "<64 lowercase hexadecimal characters>"
  }
}
```

These fields are additive and `format_version` remains `1`. Older version 1
packs may not have `name`, `environment`, `region` or `sha256`. For those packs,
read the identity from the included `opsd.manifest.yaml` and calculate its
SHA-256 directly; do not treat absent metadata as a verified identity.

## Reproducibility

The export is deterministic for the same rendered input.

That means the archive can be recreated from the same rendered directory and
should produce the same content ordering and timestamps.

See [export instructions](../how-to/exit-pack.md) and
[why state travels separately](../concepts/project-ownership.md).
