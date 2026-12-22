# Add PostgreSQL to a Kubernetes project

Start in the workspace from the [Quickstart](../tutorials/quickstart.md) with
`demo.yaml` and its adjacent `opsd.lock.yaml`. This example uses the DigitalOcean
Kubernetes foundation with the infrastructure layer only. Keep the same profile
and module versions. No cloud account is needed for this preview.

## Add the database to a copy

Choose unused names for the copy and output directory. The example assumes
`shop.yaml`, `shop/` and a database named `orders` do not already exist.

```bash
cp demo.yaml shop.yaml
opsd add database postgres shop.yaml --id orders
opsd validate manifest shop.yaml
```

Look for `Added database: orders (postgres)` and `Manifest is valid: shop.yaml`.

## Review the manifest change

```bash
git diff --no-index -w demo.yaml shop.yaml
```

Git returns status 1 when the files differ. Check the new entry under
`spec.databases` and review the size before accepting the change.

```yaml
databases:
  - engine: postgres
    id: orders
    profile: db-s-1vcpu-1gb
```

## Check the network in the generated code

```bash
opsd render manifest shop.yaml --output shop
```

Open `shop/main.tf`. Look for these two references in the generated modules.

| Module | Input | Expected value |
| --- | --- | --- |
| `postgres` | `private_network_uuid` | `local.vpc_uuid_effective` |
| `kubernetes` | `vpc_uuid` | `local.vpc_uuid_effective` |

Both modules use the same private network. Your application still needs database
credentials, connection settings and access rules.

**Stop here for a local preview.** The database has not been created.
For a deployed environment, [review the change against the existing state](../how-to/review-changes.md)
and check database costs before applying. Running a fresh deployment from
`shop/` with empty state could create a second cluster.
