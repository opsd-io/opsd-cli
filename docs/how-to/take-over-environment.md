# Reconnect a live environment after handoff

Use a reviewed [Exit Pack](./exit-pack.md) and arrange access to the original
state with its owner. See [what stays in Git and what lives in state](../concepts/project-ownership.md)
for the difference between a new preview and an existing deployment.

## Take over an existing environment

### Confirm the Exit Pack identity

Before using the pack, compare `manifest.name`, `manifest.environment`, and
`manifest.region` in `exit-pack/opsd.exit-pack.json` with the deployment
record. Recalculate SHA-256 from the exact included `opsd.manifest.yaml` bytes
and compare it with `manifest.sha256`. Stop if any value differs.

Older format version 1 packs can omit these fields. For an older pack, read
the identity from `opsd.manifest.yaml`, calculate its digest directly, and
confirm both with the owner before continuing. Missing metadata fields do not
prove which deployment the archive describes.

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
