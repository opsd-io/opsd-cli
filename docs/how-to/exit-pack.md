# Export a project as an Exit Pack

Start with a rendered project. Keep the original directory intact and choose
an unused output filename. The archive excludes local state. Supply credentials separately. Review the [archive contents](../reference/exit-pack-format.md)
for sensitive values before sharing it.

## Recreate the bundle

From the [Quickstart](../tutorials/quickstart.md) workspace, export the one-worker render.

```bash
opsd export exit-pack live --output handoff.tar.gz
```

If you [scaled the pool](./scale-workers.md), use this command instead.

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

Expect `Exported exit pack: handoff.tar.gz` for the example. Inspect `HANDOFF.md`
and the files before sharing the archive.

Before handing it to someone else, inspect `exit-pack/opsd.exit-pack.json` and
confirm the manifest name, environment, and region match the deployment record.
Check `manifest.sha256` against the exact included `opsd.manifest.yaml` bytes.
If an older version 1 pack has no identity fields or digest, read the identity
from the included manifest and calculate the digest yourself before relying on
the metadata.

- <a id="what-it-contains"></a>[Check the files included in the archive](../reference/exit-pack-format.md#what-it-contains).
- <a id="metadata"></a>[Read the metadata](../reference/exit-pack-format.md#metadata).
- <a id="reproducibility"></a>[Check reproducibility](../reference/exit-pack-format.md#reproducibility).
- <a id="new-preview-only"></a>[Validate a local preview without OPSd](./validate-exit-pack.md).
- <a id="take-over-an-existing-environment"></a>[Take over an existing deployment](./take-over-environment.md) with its original state and provider lock.
