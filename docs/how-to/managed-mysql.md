# Compare development and managed MySQL

Keep the same PrestaShop image and move database operations outside Kubernetes
for a production design. These examples describe **two fresh environments**.
Creating the second one does not migrate the first database.

## Generate two independent workspaces

Use the CLI build and tools from [Start with an application](../tutorials/application-patterns.md).
Run these commands from a new parent directory.

```bash
opsd init application stateful development
opsd init application stateful production --managed-database
diff -u development/environment.yaml production/environment.yaml
```

A diff exit code of 1 means the files differ. Follow
[Generate the files](../tutorials/application-patterns.md#generate-the-files)
in each directory in a separate shell, replacing `cd my-app` with
`cd development` or `cd production`. Keep their locks, state and credentials separate.

## Review development

In `development/preview/layers/40-applications/workloads.yaml`, look for two
Deployments. PrestaShop connects to Service `mysql` on port 3306. Prepare
`demo/shop-db` and `demo/shop-files` volume claims from `prerequisites.yaml`.
Use a fresh database. Automatic installation is enabled for this example only.

Create Secrets in namespace `demo` through your secret manager. Use distinct
passwords for `shop-db-root`, `shop-db` and `shop-admin`. The first two need a
`password` key. The last needs `email` and `password`. The app and MySQL share
only the application password from `shop-db`.

After deployment, forward the private Service on an explicitly selected demo
cluster. Stop any other process using port 8080 first.

```bash
kubectl --context "${CONTEXT:?choose the demo cluster}" -n demo rollout status deployment/mysql
kubectl --context "$CONTEXT" -n demo rollout status deployment/shop
kubectl --context "$CONTEXT" -n demo port-forward service/shop 8080:80
```

Visit `http://localhost:8080`, open a product and add it to the cart.
This development setup has downtime during updates.

## Review the production design

In `production/preview/main.tf`, find `module "mysql"`. The example requests two
database nodes on the cluster VPC and enables destroy protection for the database.
Confirm the plan, sizing, engine version and availability in your region.
The only application Deployment is PrestaShop. It retains a single
`shop-files` volume and a single replica. This is a private reference design
with no public route or guarantee of application availability.

| Input in namespace `shop` | What your team supplies |
| --- | --- |
| Secret `shop-db` | `host` and `port` from the private endpoint, `username` and `password` for a restricted account on the `prestashop` database |
| ConfigMap `shop-config` | `domain` matching your intended frontend hostname |
| Secret `shop-admin` | `email` and `password` for the store administrator |
| Claim `shop-files` | Storage for the application files, sized and backed up independently |

Both examples also require Secret `monitoring/grafana-admin` with `admin-user`
and `admin-password`. Review the generated monitoring README. Replace the
example Git source before bootstrapping Argo CD.

## Before using customer data

1. Restrict trusted sources to the intended cluster. Confirm database permissions,
   private endpoint reachability and verified TLS with the actual application
   image. The example only passes connection settings. Adapt the image or its
   configuration if it needs a CA bundle or driver changes.
2. Keep the installer private. Automatic installation is disabled. Complete a
   controlled initial install or restore the existing files, database and app
   settings together. Verify the stored connection settings after restoring.
3. For a migration, rehearse a restore on isolated data, stop writes at cutover,
   transfer the final changes and verify products and orders. Keep the previous
   database and files available for rollback. Never prune the old claims as a
   migration step.
4. Test restart and recovery, configure DNS and HTTPS if required and verify
   backups before accepting traffic. A managed database alone does not make
   the application production-ready.
