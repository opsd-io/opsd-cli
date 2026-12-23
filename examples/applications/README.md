<img src="https://opsd.io/favicon.svg" width="16" height="18" alt=""> [OPSd](https://opsd.io/) / [CLI](../../README.md)

# Run your application on Kubernetes

**Check your CLI and chart first.** Run `opsd init --help` and look for
`opsd init application`. The Kubernetes checkout must include
`modules/applications/web-app/chart/Chart.yaml`. These features are on
`main` and are absent from CLI v0.5.1 and modules-kubernetes v1.1.0.
Use compatible source revisions for the examples below. For a released
CLI without this command, [preview infrastructure locally](https://opsd.io/docs/local-preview).

[Choose a pattern](../../docs/tutorials/application-patterns.md) with
`opsd init application` or use the underlying files below. The same
`web-app` chart renders every workload.

Start with an image that your team already builds. Choose one environment
below, or copy its `spec.layers.applications` block into your Kubernetes
manifest. Each example is independent. The first target for live testing is
DOKS. These are local render examples awaiting cluster verification.

| Manifest | What to inspect | What you supply before deployment |
| --- | --- | --- |
| [internal.yaml](internal.yaml) | A single NGINX Service on port 8080 targeting port 80. No GitOps, public address or monitoring. | A cluster for the deployment step. |
| [frontend.yaml](frontend.yaml) | Public NGINX on HTTPS, an internal API, Argo CD, Grafana and Prometheus. | Your API image, registry access, configuration, Git source, domain and DNS credentials. NGINX serves its default page. |
| [catalog.yaml](catalog.yaml) | A private PostgREST API and managed PostgreSQL on the cluster VPC. | Database access rules, schema, restricted login and connection Secret. |
| [shop.yaml](shop.yaml) | PrestaShop and MySQL on the cluster, for development, with GitOps and monitoring. | A Git repository, two persistent volumes and credentials. |
| [shop-managed.yaml](shop-managed.yaml) | The same image with managed MySQL, one file volume and automatic installation off. | [Production design and prerequisites](../../docs/how-to/managed-mysql.md). |

## Preview just the application with Helm

In the CLI source checkout with the project Ruby and Helm versions, point
the helper at a trusted local checkout of modules-kubernetes. It prints
only the application resources and leaves your lock file alone.

```bash
ruby scripts/ci/preview_applications.rb ../modules-kubernetes examples/applications/shop.yaml
```

## Generate a complete project

Use a CLI and Kubernetes module revision containing the application feature.
In a fresh OPSd workspace with a DigitalOcean profile, set `OPSD_APP_ROOT`
to the CLI checkout or bundle and `OPSD_MODULES_KUBERNETES_REF` to the
reviewed Git revision containing the chart. See the [application tutorial](../../docs/tutorials/application-patterns.md#generate-the-files)
for a tested module revision. The first sync downloads modules and charts
from public repositories without cloud credentials.

Check `helm version --short` **inside the workspace**. If you use asdf,
the version selected in the CLI checkout might not carry over. To keep it
for this session, run the following from the CLI checkout before changing directories.

```bash
export ASDF_HELM_VERSION="$(awk '$1 == "helm" {print $2}' .tool-versions)"
```

Then render the internal service in your fresh workspace.

```bash
cd "$OPSD_WORKSPACE_ROOT"
helm version --short
export OPSD_MODULES_DIGITALOCEAN_REF=v0.3.0
cp "$OPSD_APP_ROOT/examples/applications/internal.yaml" demo.yaml
opsd modules sync demo.yaml
opsd validate manifest demo.yaml
opsd render manifest demo.yaml --output preview --include-platform
cat preview/layers/40-applications/README.md
cat preview/layers/40-applications/workloads.yaml
```

Review `opsd.lock.yaml` alongside the manifest. An older workspace can
adopt a new module revision with `opsd modules sync demo.yaml --update`
after reviewing the provider and platform pins. Use
`opsd validate manifest demo.yaml --platform` to check Terraform, OpenTofu,
Helm and Kubernetes schemas on a machine that can run provider plugins.

To try your image, edit the repository, tag or digest and `containerPort`.
Render to a fresh directory, then compare the results.

```bash
opsd render manifest demo.yaml --output next --include-platform
diff -u preview/main.tf next/main.tf
diff -u preview/layers/40-applications/workloads.yaml next/layers/40-applications/workloads.yaml
```

An image-only change should leave the infrastructure and Service selector
intact. Restore the original image revision to roll back the Deployment.
Retain the old image in the registry. Database migrations and persistent
files need a separate recovery plan.

## Before deploying

The examples pin a schema version for local checks. Select a DOKS release
available in your region, size the node pool, restrict control-plane access,
verify the context and review the plan and costs. Nodes, volumes, managed
databases and load balancers can incur charges. Use an isolated environment.

Create the namespaces, Secrets, ConfigMaps and claims listed in the rendered
layer README first. Create Secrets through your secret manager or provision
them separately. An External Secrets installation still needs a configured
store and ExternalSecret resources. Keep credential values out of the
manifest, Git, terminal history and the Exit Pack. Plain env strings are
copied into the output. Rotate credentials separately and restart affected
pods to reload environment variables.

Choose a single owner for each workload.

- With GitOps, replace the example repository, branch and environment path.
  Set up the private repository credentials separately if required. Commit
  the reviewed `layers/` tree beneath that environment path, then bootstrap
  Argo CD. The `opsd-applications` Application watches `layers/40-applications`.
  Argo CD reconciles all workloads there. Keep Helm sources outside that
  directory. The monitoring examples need `monitoring/grafana-admin` with
  keys `admin-user` and `admin-password`. Grafana stays internal.
- For the standalone internal example, after checking the target cluster,
  apply just `preview/layers/40-applications/workloads.yaml` using kubectl.
  Forward `service/web` on `8080:8080` and check the NGINX page on localhost.

### Public frontend and private API

Choose your real hostname, ACME email, domain filter and a unique DNS owner ID.
Use non-overlapping VPC-native subnets. The HTTPS route uses the selected
Gateway listener. DOKS provisions the load balancer for the Gateway. The API
keeps its ClusterIP. ClusterIP alone does not isolate it from other pods.
Replace the placeholder API image with one listening on port 3000 and
prepare `demo/registry-pull`, `demo/api-config` and `demo/api-auth`.

For DNS-01 issuance, provide `cert-manager/digitalocean-dns` with key
`access-token`. The example starts with ACME staging. Use production only
after checking the challenge, domain and certificate. For automatic records
provide the same key in a separately scoped `external-dns/digitalocean-dns`
Secret. For manual DNS, remove the external-dns component and point the
hostname at the Gateway address yourself. The ACME solver still needs DNS
access. For internal load balancing use the private Gateway profile with
its own hostname and `gateway: private`. Keep private names out of public DNS.

Check the Gateway address, HTTPRoute Accepted and ResolvedRefs conditions,
certificate readiness and DNS answer. Verify the frontend response over
trusted HTTPS and access the API via `api.demo.svc.cluster.local:8080` from
an allowed pod. The sample frontend does not call the API.

### PostgreSQL catalog

Allow the cluster as a trusted database source and use the private endpoint
with TLS. Prepare a dedicated login called `catalog_api`. On an empty demo
database, use an authorized database owner to create a read-only API.

```sql
CREATE SCHEMA api;
CREATE TABLE api.products (id integer PRIMARY KEY, name text NOT NULL);
CREATE ROLE catalog_reader NOLOGIN;
GRANT USAGE ON SCHEMA api TO catalog_reader;
GRANT SELECT ON api.products TO catalog_reader;
GRANT catalog_reader TO catalog_api;
INSERT INTO api.products VALUES (1, 'Demo product');
```

Store the restricted login URI in `default/catalog-db` under `uri`. Check
`GET /products` through a port-forward to Service `catalog` on port 80.
Expect the inserted row. A request using the anonymous role should be unable
to write. See the [PostgREST tutorial](https://docs.postgrest.org/en/v14/tutorials/tut0.html).

### Private demo shop

Use the [PrestaShop image](https://github.com/PrestaShop/docker) with a fresh
MySQL instance in namespace `demo`. MySQL runs in the cluster for this demo.
Prepare two empty, independent ReadWriteOnce claims in that namespace
using [shop-storage.yaml](prerequisites/shop-storage.yaml). Each mount
uses the `data` subdirectory of its claim. Keep the claims outside the
auto-pruned application directory. Prepare these Secrets in `demo`.

| Secret | Keys | Used by |
| --- | --- | --- |
| shop-db-root | password | MySQL bootstrap only |
| shop-db | password | MySQL user `shop` and PrestaShop |
| shop-admin | email, password | Initial store administrator |

Use distinct randomly generated passwords. The sample initializes the
database once. Never point it at customer data. After Argo CD sync, check
the rollout and access the store through localhost.

```bash
kubectl --context "$CONTEXT" -n demo rollout status deployment/mysql
kubectl --context "$CONTEXT" -n demo rollout status deployment/shop
kubectl --context "$CONTEXT" -n demo port-forward service/shop 8080:80
```

Open http://localhost:8080 and confirm the storefront loads. Check that a
test product survives a pod restart. Avoid collecting real personal or payment
data. Back up files and MySQL together before any upgrade. This single-replica
setup uses Recreate and has downtime during updates.

## Removal and handoff

For GitOps, review automated prune before removing a workload from the source
manifest. Render again, review the diff and remove obsolete generated files
from Git. With direct kubectl ownership, remove the reviewed old resources
separately. Check DNS records, certificates, Gateway load balancers, disks,
database and backups before retiring the cluster. Upsert-only DNS can leave
records behind. Keep data until its owner approves removal. The Exit Pack
contains the rendered workloads and their list of dependencies. Transfer
credentials, registry access, volumes and database backups separately.

## Add a diagram to the tutorial

Put a validated application YAML here and add a group to `applicationDiagrams`
in `docs/website.json`. Give the group a unique `id`, a short `label`, a
`summary` and an `anchor` matching a section in the application tutorial.
Each variant names a `file` without the YAML extension. Give variants a
`title` when comparing several environments.

The website reads the cluster, services, ports, replicas, volumes, gateways,
DNS and data services from the manifest at documentation sync. For connections
hidden behind Secrets, use a pair such as `["api", "database/orders"]` under
`links`. The first name is the workload key. The second is the resource type
and ID, for example `workload/mysql`, `cache/sessions` or `database/orders`.
A link documents an intended connection. It never provisions access.
Only include resources the provider supports. The DOKS foundation currently
requires Spaces to be managed separately.
