# Start with an application

Generate an editable Kubernetes project for a container your team already builds.
This tutorial uses the bundled examples and stops at file review. You need Git,
Helm and a CLI build whose `opsd init application --help` lists the patterns below.
If your installed release lacks the command, use a [source checkout](../contributing/development-setup.md)
that includes it. No cloud account is needed.

## Choose a starting point

Run **one** command from an existing parent directory. Use a new directory name
instead of `my-app` if it already exists. The examples use DigitalOcean in
`fra1` and a pinned Kubernetes version for local validation.

### Internal service

```bash
opsd init application internal my-app
```

Start here for a first render. A ClusterIP Service accepts traffic on port 8080
inside the cluster and sends it to an NGINX container on port 80. There is no
public address. Replace the image, container port and readiness path in
`spec.layers.applications.components.web-app.values.workloads.web` to try your own app.

### Public web app

```bash
opsd init application public my-app
```

A public Gateway routes HTTPS requests to the frontend. The API has its own
internal Service. The sample NGINX page does not proxy API calls. Supply your
frontend and API images, registry access, domain, DNS credentials and certificate
settings. The example uses a staging certificate issuer. Check the HTTPRoute
in the rendered workloads and the Gateway under `layers/10-infrastructure/`.

### API with a managed database

```bash
opsd init application managed-database my-app
```

PostgREST reads a connection URI from the `uri` key of Secret `default/catalog-db`.
Look for the PostgreSQL module in `main.tf`. Your team supplies the database
schema, restricted login, trusted sources and connection Secret. The database
runs outside Kubernetes on the same private network.

### Stateful application

```bash
opsd init application stateful my-app
```

PrestaShop and MySQL each use a private Service and a separate volume for
development. To keep the same app while placing the database outside the cluster,
[compare both database layouts](../how-to/managed-mysql.md).

## Generate the files

The starter writes `environment.yaml`, a workspace `.gitignore` and, where needed,
`prerequisites.yaml` for namespaces and sample volume claims. Review the region
in the manifest. Selecting a profile later does not edit the file.

```bash
cd my-app
git init
export OPSD_WORKSPACE_ROOT="$PWD"
unset OPSD_PROFILE
printf 'digitalocean\nfra1\n' | opsd config profile create preview
opsd config profile use preview
opsd validate manifest environment.yaml
opsd verify config environment.yaml
export OPSD_MODULES_DIGITALOCEAN_REF=v0.3.0
export OPSD_MODULES_KUBERNETES_REF=2eb2a6252fcd80424157ff765a802eeae08d0a25
opsd modules sync environment.yaml
opsd render manifest environment.yaml --output preview --include-platform
cat preview/layers/40-applications/README.md
opsd diff preview --manifest environment.yaml
git status --short
```

The first sync downloads modules and charts. Expect `No changes` from the diff
on a fresh render. That compares local files only. Review `environment.yaml`,
`opsd.lock.yaml`, `.gitignore` and any prerequisites before committing.
The local `preview/` directory is ignored. For GitOps, copy the reviewed
`layers/` tree to the configured path in your own repository.

## Inspect the result

Open `preview/layers/40-applications/workloads.yaml` and find the Service and
Deployment for each workload. Compare the image, target port and Secret names
to your manifest. Edit an image tag or digest, render to a fresh directory
and compare the workloads. [Configure your container](../how-to/configure-workload.md)
before deploying.

Before any cloud deployment, resolve verification warnings, choose an available
cluster version, restrict control-plane access and replace example Git URLs.
Check the plan and costs. Provision credentials separately. Generating the
project does not deploy a cluster or publish an endpoint.
