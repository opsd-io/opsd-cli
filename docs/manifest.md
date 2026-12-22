# OPSd Manifest Contract

This document defines the `opsd.io/v2alpha1` manifest contract used by OPSd
CLI.

The machine-readable OPSd contract and rule packs live in
[`./contract.yaml`](./contract.yaml).

The `v2alpha1` model keeps blueprints as the starting point for environment
bootstrap, but moves the long-term source of truth into the manifest itself.

It is intended to support:

- initialization from a predefined blueprint and variant
- additive and subtractive infrastructure changes over time
- repeated validate -> render -> apply workflows
- managed OpenTofu output generated from structured manifest sections

## YAML input

Use a single YAML document per environment file. Keys must be unique within
each mapping, including mappings inside lists. Write fields explicitly instead
of using YAML merge keys or aliases. If a file contains multiple documents,
split them into separate files before running a mutation. Duplicate-key errors
identify the lines of both definitions so you can choose the intended value.

## Saving manifest edits

CLI edits such as `opsd scale` and the corresponding MCP tools require a
writable regular file and permission to create files in its directory.
Use the actual file path for a symbolic link. OPSd refuses files with
multiple hard links because replacing one name would leave the others
pointing to the previous manifest.

OPSd validates the edit, writes a temporary file in the same directory,
and syncs it before renaming it over the original. It preserves the owner,
group and ordinary Unix permission bits. If writing or replacement fails,
the original stays in place. Correct the reported problem and retry.
A successful edit serializes the YAML again, so comments and formatting
can change.

OPSd serializes the final check and replacement with a directory lock.
If the manifest changed or disappeared during the edit, review the latest
file before retrying. Other editors may ignore this advisory lock, so avoid
saving the same manifest concurrently.

## Offline structural validation

The [Environment schema](../lib/opsd/manifest/environment-v2alpha1.json)
uses JSON Schema draft 2020-12. Its identifier is
`https://opsd.io/schemas/v2alpha1/environment.json`. Use the bundled file
for editor or CI validation. No remote lookup is required. The CLI and MCP
use this same file for document structure, required keys, scalar types and
nested collections. Quote string tags and label values that YAML could
interpret as numbers or booleans. Null documents and non-string names now
fail validation before rendering.

Run `opsd validate manifest <file>` for additional provider capabilities,
resource references, DNS, GitOps and lifecycle checks. Passing the schema
alone does not establish that the selected module version supports a policy.

## Blueprint lookup and defaults

For an active provider, the catalog reads product blueprint YAML files from
the workspace's `modules/<provider>/blueprints` directory first. If that
directory is absent, offline discovery checks the selected repository's
cached `main` and then other refs in reverse lexical order. A local
directory takes precedence even when empty. Sources are never combined.
Without an available provider the catalog returns no blueprints.

OPSd checks cached Git checkouts before using their profiles, blueprints
or modules, including offline. If the cache has changed, save your edits
and move the reported checkout outside the cache. Retry online with the
same ref to download a clean copy. OPSd never resets local changes for you.
Keep development edits in a workspace checkout under `modules/<provider>`.

Each new checkout under `.opsd/cache/releases/<provider>/` uses a key
derived from the provider, normalized repository URL and exact Git ref.
For example, `release/qa` and `release-qa` have independent entries.
An older checkout can be reused when its Git origin and checked-out
branch, tag or commit confirm the requested identity. Otherwise, retry
online with the same repository and ref to populate a separate entry.
OPSd leaves the old directory in place.

After `opsd modules sync`, a new `init blueprint` verifies the synchronized
provider files against `opsd.lock.yaml` and records the pinned repository,
release and full Git commit. The provider's own checkout can also supply a
revision. If an unpacked provider has no verifiable revision, restore its
original lock before initializing another environment. A parent Git
repository cannot supply the provider revision.

A manifest uses its adjacent lock first. For a nested manifest with no
adjacent lock, OPSd uses the synchronized lock at `OPSD_WORKSPACE_ROOT`.
Standard remote renders use the full locked commit in every Git source,
including when built from synchronized modules. The lock retains the release
tag for reference. Unversioned workspace previews use local paths.
Platform renders continue to reference the verified local trees.

Manifest validation, config verification, edits and rendering use the same
provider revision for profiles, add-ons and blueprint rules. A release lock
selects its own checkout and verifies the commit, even if the cache also
contains `main`. A synchronized lock selects the verified workspace tree.
Missing metadata in the selected tree cannot be supplied by another release.

Without a lock, a local provider with a blueprint directory still takes
precedence. For offline cache lookup, an explicit provider ref such as
`OPSD_MODULES_DIGITALOCEAN_REF=v0.3.0` requires that revision. Only an
unqualified cache lookup can select `main` or another available revision.

If the locked release is missing offline, CLI and MCP report
`Provider modules for digitalocean at v0.3.0 are unavailable` for that
example. Restore the matching cache or run `opsd modules sync demo.yaml`
with network access, replacing `demo.yaml` with the manifest path.
Keep the existing lock to reuse its pins. Retry validation before rendering.

For a pinned render, the provider, repository, version and full commit in the
lock must match `spec.provider` and `spec.origin.modules`. When upgrading,
verify the new provider release and update the manifest's module fields
together. A mismatch stops the render before it publishes the directory or
rewrites the workspace lock. Local previews without a Git revision cannot be
exported as an Exit Pack.

Initialization preserves explicit blueprint resources, layers, GitOps
settings and policy overrides. A Kubernetes fragment with no layer mapping
now receives the same five default layers as the family preview. An explicit
empty mapping stays empty. The preview has no pinned origin and its sample
GitOps repository is never added to a provider blueprint automatically.

## What you can change on DigitalOcean Kubernetes

Start with `opsd describe blueprint kubernetes-foundation --variant kubernetes`.
The tables and YAML examples later in this reference also cover other
infrastructure models. For DOKS, use the following operations on the
`kubernetes` variant. These examples assume a fresh `demo.yaml` and the
default group ID `cluster`. Use the IDs from your own manifest after renaming
resources.

| Task | Supported operation | What to check in a fresh render |
| --- | --- | --- |
| Change a fixed worker count | `opsd scale compute-group demo.yaml cluster --replicas 2` | `node_count = 2` in `opsd.auto.tfvars` feeds the Kubernetes module in `main.tf`. |
| Set autoscaling limits | With `config.node_auto_scale: true`, edit `config.node_min_nodes` and `config.node_max_nodes`. | Both bounds reach the pool. Fixed-count scaling is rejected. |
| Resize a worker | The v0.3.0 catalog only offers `s-2vcpu-4gb` for `resize compute-group`. Selecting it again is a no-op unless it replaces a different explicit `config.node_size`. | Check `node_size`. An unsupported profile fails before saving. |
| Add a database | `opsd add database postgres demo.yaml --id primary-db` or use `mysql`. Up to two databases are supported. | Check the database module and project reference in `main.tf`. |
| Add a cache | `opsd add cache valkey demo.yaml --id session-cache` | Check the single `valkey` module and project reference. |
| Resize a database or cache | `opsd resize database demo.yaml primary-db --profile db-s-2vcpu-4gb` or `opsd resize cache demo.yaml session-cache --profile db-s-2vcpu-4gb` | The default size is `db-s-1vcpu-1gb`. Only the selected module changes. |
| Remove a database or cache | `opsd remove database demo.yaml primary-db` or `opsd remove cache demo.yaml session-cache` | The module and its references disappear. Check the plan for data loss before applying. Protected entries cannot be removed. |

For an autoscaled pool, the minimum defaults to 1 and the maximum to 3.
Both must be positive integers. The minimum may equal the maximum but cannot
exceed it. When setting a minimum above 3, also set an appropriate maximum.

By default, OPSd creates a VPC. To reuse a network, set `create_vpc: false`
and `vpc_uuid` in the same compute group’s `config`. Use the full UUID, such as
`e26a6c58-314c-4a56-b575-8b2f48dcc85f`, in place of a network name.
Local validation checks the UUID format. Confirm the network belongs to the
intended account and region before deploying.

For a fixed pool, `config.node_count` determines the worker count and defaults
to one when omitted. The schema also requires a positive `replicas` value.
**CLI 0.3.0** only writes `replicas` during scaling. On that release edit both
fields by hand. The updated command writes both together. When an older
manifest disagrees, validation and rendering warn and preserve the effective
worker count. Inspect the previous render and current state before choosing
the intended value. To retain two existing workers, set both values to two.
A repeated request for the same count leaves the effective configuration
unchanged.

### Check the first change locally

Run these commands from the workspace with the updated CLI. Use unused output
paths. On CLI 0.3.0, substitute the manual edit described above for the scale
command.

```bash
opsd render manifest demo.yaml --output before
opsd scale compute-group demo.yaml cluster --replicas 2
opsd validate manifest demo.yaml
opsd verify config demo.yaml
opsd render manifest demo.yaml --output after
diff -u before/opsd.auto.tfvars after/opsd.auto.tfvars
```

With the default fixed pool, the only difference in this file should be
`node_count` changing from one to two. The system `diff` command returns 1
when it finds a difference. A policy warning from `verify config` can still
require attention. For an existing environment, follow the
[review and state continuity guide](./how-to/review-changes.md) before
running a plan.

### Repair an older manifest

CLI 0.3.0 could save the following entries without generating the requested
resources. The updated CLI checks edits, hand-written YAML and older pinned
blueprints before publishing output. Keep a copy of your manifest and check
whether someone manages the resources separately before removing entries.

| Unsupported DOKS request | How to proceed |
| --- | --- |
| Add a second compute group or remove the only group | Keep exactly one group of type `cluster`. Use its pool settings to change capacity. |
| Add a VM under `spec.nodes` | Move the intended settings to `spec.layers.infrastructure.components.bastion`. For SSH access supply key references or public keys and `ssh_allow_cidrs`. Check `bastion-access.md` after enabling the component. Remove the old node entry. |
| Add or attach a direct load balancer | Remove `spec.load_balancers` entries and associated `attach_to` references. For Kubernetes ingress, review the separate Gateway API prerequisites and costs. No Gateway is enabled automatically. |
| Add Spaces or a CDN endpoint | Manage these resources separately. Remove unsupported `spec.cdn_endpoints`, their `spec.object_storage` origins and stale links together. |

Use `opsd remove` with the original ID if the result is valid. Removing an
old load balancer clears its attachments. Removing an object storage origin
also removes dependent CDN entries. Removing only the endpoint leaves an
unsupported origin, so the edit fails without saving. If multiple unsupported
sections remain, correct them together in the YAML, retain empty arrays and
run validation again. Review lifecycle protection before changing any entry.

The [offline regression suite](../test/doks_mutations_test.rb) uses the
[DigitalOcean v0.3.0 blueprint](https://github.com/opsd-io/modules-digitalocean/blob/43831065adb68e6a4464da1d7686e5fb89c974ae/blueprints/kubernetes-foundation.yaml).
Run `ruby -Ilib:test test/doks_mutations_test.rb` from the CLI checkout or set
`OPSD_TEST_DIGITALOCEAN` to a provider checkout to check another catalog.
It checks rendered files, failed edits and cleanup. Live provisioning,
worker replacement, connectivity and database migration require separate
qualification.

## Lifecycle

The intended lifecycle is:

1. initialize an environment from a blueprint and variant
2. persist the chosen blueprint/variant as manifest origin metadata
3. evolve the manifest over time as the source of truth
4. validate the manifest
5. render managed OpenTofu output
6. apply via OpenTofu

In this model:

- the blueprint is the starting point
- the manifest is the long-term source of truth
- rendered OpenTofu output is a managed artifact

## DNS Model

When OPSd manages a DigitalOcean DNS zone, the zone is owned by the generated
setup and can carry both the primary application records and any extra
domain-based records the environment needs.

The intended split is:

- `exposure.dns.record` for the main public application host
- `exposure.dns.records` for supplementary records such as `MX`, `TXT`, `SRV`,
  `A`, or `CNAME`

When a droplet-family environment needs a DNS `A` record to follow a managed
node, the record may use `target_ref` instead of a literal IP. The renderer
resolves that logical reference during export so the final stack still receives
an actual address.

This keeps the web entrypoint explicit while still allowing the same managed
zone to support mail, verification, and other name-based services.

## Contract Shape

```yaml
apiVersion: opsd.io/v2alpha1
kind: Environment

metadata:
  name: <environment-name>
  environment: <development|staging|production>
  region: fra1  # DigitalOcean example. Select a region supported by your provider.
  tags: []
  labels: {}

spec:
  provider: <provider>

  origin:
    blueprint: <blueprint-id>
    variant: <variant-id>
    family: <family>
    stack: <stack>
    modules:
      repo: <modules-repository-url>
      version: <release-or-tag>
      commit: <resolved-commit-sha>

  defaults: {}

  compute_groups: []
  nodes: []
  databases: []
  caches: []
  load_balancers: []
  object_storage: []
  cdn_endpoints: []
  policies: {}
```

## Top-Level Sections

### `metadata`

Shared environment metadata.

`metadata.name` is expected to serve as the stable environment identity and the
logical project/namespace name used during rendering.

For DigitalOcean Kubernetes, OPSd uses this name for the cluster and derives
names such as the VPC name from it. Use lowercase ASCII letters, digits and
internal hyphens for both `metadata.name` and `spec.compute_groups[0].config.node_pool_name`.
For example, use `acme-prod-1` and `workers-1`. OPSd rejects invalid names before
writing a new render or changing the module lock. It never silently renames
an existing environment.

The profile region supplies a default for new manifests only. Existing
manifests always use their own `metadata.region`. Both wizards, validation,
config verification and rendering check the same local DigitalOcean list.
This works offline without credentials and does not check live capacity.

If DigitalOcean introduces a region before the next OPSd release, confirm
its slug and DOKS availability with the provider. Add the slug to
`OPSD_DIGITALOCEAN_EXTRA_REGIONS` in each shell and CI job that uses it.
For example, `export OPSD_DIGITALOCEAN_EXTRA_REGIONS=xyz1` uses a fictional
slug. Separate multiple slugs with commas. Use three lowercase ASCII letters
followed by a positive integer. OPSd rejects unknown slugs until you explicitly
add them or install a version that includes them.

### `spec.provider`

The source-of-truth provider for the manifest.

### `spec.origin`

Records which blueprint and variant the manifest started from, together with
the pinned provider module release used during initialization.

This section preserves bootstrap provenance, but does not override later user
customization of the manifest.

### `spec.defaults`

Shared environment defaults that may be reused during rendering, such as:

- project name
- network name
- DNS zone

This section is intentionally lightweight and may evolve further.

### `spec.compute_groups`

Describes repliable compute workloads.

This section is intended for groups such as:

- API nodes
- worker nodes
- frontend nodes

### `spec.nodes`

Describes singleton compute resources that should not be modeled as groups.

Examples:

- bastion
- cron host
- migration host

### `spec.databases`

Describes relational or similar database resources required by the environment.

### `spec.caches`

Describes cache resources required by the environment.

### `spec.load_balancers`

Describes public or private load balancers and their configuration.

### `spec.object_storage`

Describes object storage resources such as private asset buckets.

### `spec.cdn_endpoints`

Describes CDN-backed public delivery endpoints rooted in object storage.

### `spec.compute_groups[].security`

Describes optional security policy hints that should be rendered into
provider-specific infrastructure.

The current manifest model keeps egress intentionally simple by exposing a
small preset set instead of raw firewall rule authoring.

#### `spec.compute_groups[].security.egress`

Controls outbound firewall behavior for public droplets and similar hosts.

Supported presets:

- `open` - allow general outbound traffic
- `web` - allow DNS, HTTP, HTTPS, and NTP
- `dns_only` - allow DNS-only outbound access

### `spec.policies`

Defines manifest/render lifecycle policies, such as drift detection and whether
rendered output is treated as managed-only.

### `spec.layers`

Defines the ordered platform layers requested for a Kubernetes environment. The
provider implements the infrastructure details for each layer while the
manifest keeps the logical contract consistent across clouds.

The canonical layers and their fixed render order are:

| Order | Layer | Directory | Purpose |
| ---: | --- | --- | --- |
| 0 | `bootstrap` | `00-bootstrap` | Initial Argo CD installation and GitOps hand-off. |
| 10 | `infrastructure` | `10-infrastructure` | Provider and cluster infrastructure integrations. |
| 20 | `monitoring` | `20-monitoring` | Metrics, logs, alerts and dashboards. |
| 30 | `tools` | `30-tools` | Ingress, certificates, DNS and registries. |
| 40 | `applications` | `40-applications` | Application namespaces and workloads. |

The order and directory names are owned by OPSd and cannot be changed in the
manifest. Every declared layer requires an explicit boolean `enabled` flag.
Omitted layers use the defaults from the layer contract: `bootstrap` and
`infrastructure` are enabled; the remaining layers are disabled.

#### Bastion access

The infrastructure layer may include an optional `bastion` component. When it
is enabled, the DigitalOcean renderer provisions a bastion in the cluster VPC,
assigns a Reserved IP, and allows both its Reserved IP and primary public IPv4
through the DOKS control-plane firewall. DigitalOcean SSH key references and
additional inline public keys are separate inputs. Inline keys may include a
description for generated handoff documentation:

```yaml
spec:
  layers:
    infrastructure:
      enabled: true
      components:
        bastion:
          enabled: true
          values:
            user: bastion
            digitalocean_keys:
              - ref: platform-admin-key
                description: Platform team key
            authorized_keys:
              - key: ssh-ed25519 AAAA... alice@example
                description: Alice laptop
            ssh_allow_cidrs:
              - 198.51.100.0/24
            control_plane_cidrs:
              - 203.0.113.10/32
            egress_preset: web
```

Disabling the component removes the bastion and its Reserved IP. Kubernetes
credentials are not installed on the bastion; access is expected to use a
local SSH tunnel or `ProxyJump`. The module provisions and hardens the SSH
server, disables root and password authentication, and stores authorized keys
under `/etc/ssh/authorized_keys/<user>` instead of the user's home directory.
To grant a third party SSH access, add their public key to
`values.authorized_keys` with a description, review and commit the manifest
change, and allow their source range in `ssh_allow_cidrs`. The private key
stays with its owner and must not be added to the manifest, repository, or
bastion. All configured keys authenticate as the configured bastion user; they
do not create separate Linux accounts. Revoke access by removing the public key
and applying the updated configuration. Existing SSH sessions must be ended
separately.

For a Kubernetes foundation, the control-plane firewall is enabled when the
bastion is enabled or when `control_plane_cidrs` is configured. Configuration
verification warns when the firewall is disabled or when a `/0` source exposes
the Kubernetes API to unrestricted public access.

### Client GitOps repository

Kubernetes cluster delivery can identify the client-owned repository that Argo
CD will reconcile. The renderer writes only these non-secret source fields to
`opsd.layers.yaml`; repository credentials must be supplied separately during
bootstrap and must not be embedded in the URL or manifest.

```yaml
spec:
  compute_groups:
    - id: primary
      type: cluster
      delivery:
        mode: gitops
        source:
          mode: github
          github:
            repository_url: https://github.com/acme/platform.git
            revision: main # Defaults to main when omitted.
            environment_path: environments/production
```

`repository_url` must be an HTTPS or SSH URL without embedded credentials.
`environment_path` is a relative path within the repository; `..` segments are
not allowed. The revision may name a branch, tag, or commit.

Older blueprints can use `repository: owner/repository` with an optional
`branch`. The unedited `replace-with-your-github-repository` placeholder
keeps GitOps unconfigured. A branch alone or a malformed repository name
fails validation.

#### Access to a private GitOps repository

The operator or CI job that checks out the infrastructure repository needs
read access to it. Publishing rendered layers also requires write access to
the target branch. Argo CD fetches the committed layers with its own
repository credential, scoped to read access. Configure that credential even
when the operator can already clone the repository.

After provisioning, select the target Kubernetes context and load the
matching credential into the shell environment from your secret manager.
For HTTPS with a GitHub App, use an
[installation access token](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/authenticating-as-a-github-app-installation).

| Repository URL | Variables for `opsd bootstrap` |
| --- | --- |
| `https://github.com/acme/platform.git` | `OPSD_ARGOCD_REPO_USERNAME` and `OPSD_ARGOCD_REPO_PASSWORD`. Use a repository-scoped read token as the password and the username required by its credential type. For a GitHub App installation token, use `x-access-token`. |
| `ssh://git@github.com/acme/platform.git` | `OPSD_ARGOCD_REPO_SSH_PRIVATE_KEY`. Add the matching public key to the repository as a read-only deploy key and ensure Argo CD trusts the Git server's SSH host key. |

For noninteractive bootstrap, set `EXPECTED_CONTEXT` from the reviewed
deployment record. The active context must match. In a terminal, omit
`--context` to confirm by typing the displayed name exactly. Press Enter
without a name to cancel. Review [bootstrap target selection](./reference/commands.md#choose-the-bootstrap-target)
before deploying.

```sh
opsd bootstrap --context "${EXPECTED_CONTEXT:?Set the reviewed Kubernetes context}" --manifest environment.yaml
```

OPSd waits for the cluster and applies the credential as the Argo CD
repository Secret in the `argocd` namespace. Keep credential values in the
secret manager and the cluster Secret, with no values in the manifest, URL,
rendered output, or CI logs. Bootstrap installs the supplied credential
once per invocation. If it expires, arrange to update the Secret before
expiry so Argo CD can continue fetching. Public repositories can leave the
credential variables unset.

#### Initial GitOps hand-off

When these GitOps fields are present, rendering creates the root Application,
one AppProject per canonical layer, and one layer Application per canonical
layer. Commit the generated `layers/00-bootstrap/argocd/` subtree beneath
`environment_path` in the client repository. The root Application watches that
Argo CD configuration subtree recursively, then manages the AppProjects and
layer Applications. Each layer Application watches its corresponding
`layers/<NN-name>` directory and enables automated sync, pruning and
self-healing. Its `argocd.argoproj.io/sync-wave` annotation uses the canonical
layer order (`0`, `10`, `20`, `30`, `40`), making the order explicit and stable
in Argo CD. The bootstrap configuration also restores Argo CD's Application
health assessment, so parent sync waves wait for each child Application to
become healthy before advancing. The bootstrap layer Application excludes the
`argocd/` subtree so the root Application remains its sole owner.

For the initial hand-off, apply the generated `projects/bootstrap.yaml` and
`root-application.yaml` once with the configured Kubernetes context. The root
Application then reconciles the remaining Argo CD configuration from the
client repository.

The bootstrap AppProject is limited to the `argocd` namespace and AppProject
creation; platform-layer projects can deploy cluster-scoped resources from the
selected client repo. Argo CD remains private: use `kubectl port-forward` to
reach its service from a workstation. When the Kubernetes API is only reachable
through the bastion, establish the documented API tunnel first and run
port-forwarding locally. Kubernetes credentials stay on the workstation.

Older manifests using `repository: owner/repo` and `branch` remain accepted;
they resolve to the GitHub HTTPS URL and default to the repository root (`.`).
New manifests should use the explicit URL, revision, and environment path
fields above.

When the bastion is enabled, rendering also produces `bastion-access.md` with
operator examples for direct SSH access, Kubernetes API tunnels, private
database tunnels, and a reusable `~/.ssh/config` alias. The generated guide
keeps kubeconfig and database credentials on the operator workstation.

The renderer materializes the ordered layer plan and, when configured, the
GitOps resources. `opsd render --include-platform` also renders the Helm charts
currently supported by the CLI and enabled by the manifest. Application
workloads come from the client GitOps repository.

#### Layer components

Component identifiers are module IDs, but the CLI currently recognizes a
defined set of platform components; adding a module to the catalog alone does
not make the CLI render it. Current Helm chart rendering covers `argocd`,
`external-dns`, `external-secrets`, `cert-manager`, and the monitoring
components below. Other recognized components, such as `bastion` and
`gateway-api`, are rendered through their
DigitalOcean or DOKS-specific paths and are not Helm charts. Check the module
documentation and examples before selecting a component.

```yaml
spec:
  layers:
    infrastructure:
      enabled: true
      components:
        external-dns:
          enabled: true
          values:
            domain_filters:
              - example.com
            txt_owner_id: production
          provider_overrides:
            digitalocean:
              values:
                policy: upsert-only
```

Every selected component requires an explicit boolean `enabled` value. A
component cannot be enabled while its parent layer is disabled. Component
values are merged in this order, from lowest to highest precedence:

1. The module's defaults file from `spec.defaults` in `module.yaml`.
2. Optional chart values from `extensions/<provider>/<module-id>/values.yaml`
   in the same Kubernetes module revision.
3. Manifest component `values`.
4. Manifest `provider_overrides.<provider>.values`.

Only the selected provider participates. Nested mappings merge recursively.
Lists and scalar values replace earlier values. For example, a module can
set a default Loki retention period of `7d`, the DigitalOcean extension can
set `14d`, and the manifest can set `21d`. Adding the override below makes
the effective retention period `30d` on DigitalOcean.

```yaml
spec:
  layers:
    monitoring:
      enabled: true
      components:
        loki:
          enabled: true
          values:
            loki:
              limits_config:
                retention_period: 21d
          provider_overrides:
            digitalocean:
              values:
                loki:
                  limits_config:
                    retention_period: 30d
```

The provider module release is recorded in `spec.origin.modules`. The
Kubernetes module repository commit and individual Helm chart versions and
digests are recorded separately in `opsd.lock.yaml` under
`kubernetes_modules` and `helm_charts`. Keep client overrides in the manifest.
Editing synchronized module files invalidates the lock.

After `opsd modules sync demo.yaml`, use `opsd validate manifest demo.yaml --platform`
or `opsd render manifest demo.yaml --output preview --include-platform` to
check chart values. The ordinary manifest check covers the manifest structure
and provider rules. Platform operations additionally validate every enabled
official chart against its pinned schema before starting Helm. ExternalDNS
inputs are translated to chart keys first. The same merged monitoring values
go to Helm and the generated Argo CD applications. Bootstrap with `--manifest`
checks the Argo CD values using the module revision selected for bootstrap.

An error such as `Kubernetes module alloy: values.alloy.extraEnv[0].value
must match ^https?://` identifies the module and the effective chart field.
Check the selected provider override first, then the component values and
the two defaults files. Correct the source and retry with a fresh output
path. Official modules require strict validation. Custom modules can opt
into permissive mode in their metadata.

#### Monitoring

The monitoring layer is opt-in. Enable the individual components to render
cluster metrics and dashboards, log storage, and Kubernetes log collection:

```yaml
spec:
  layers:
    monitoring:
      enabled: true
      components:
        kube-prometheus-stack:
          enabled: true
        loki:
          enabled: true
        alloy:
          enabled: true
```

Run `opsd modules sync <manifest>` and then `opsd render manifest <manifest>
--output <directory> --include-platform`. Use `modules sync --update` when an
existing lock pins a Kubernetes module revision without the monitoring
charts. The CLI renders the locked chart archives into `platform/helm/`. For a
GitOps manifest it also writes Argo CD applications into `layers/20-monitoring/`
and updates the monitoring AppProject. Commit those applications and the
updated bootstrap configuration to their corresponding paths in the GitOps
repository. Argo CD installs the same chart versions and values into
`monitoring`. Alloy expects Loki in that namespace by default.

The defaults use the cluster's default storage class. Override storage or
retention through the component's `values` or `provider_overrides`.
Grafana is private by default. An optional public route requires a matching
HTTPS hostname, an `https` Gateway listener, secure cookies, and an existing
operator Secret. See the [monitoring module examples](https://github.com/opsd-io/modules-kubernetes/tree/main/modules/monitoring/kube-prometheus-stack/examples)
for Grafana access, Loki in Explore, and optional notification receivers.
Use Secret references for credentials in the manifest and GitOps values.

#### Application workloads

Enable `spec.layers.applications` and its `web-app` component to run prebuilt
images. Set `values.workloads` to a map keyed by Service name. Use a
Kubernetes module revision that contains the bundled web-app chart.

```yaml
spec:
  layers:
    applications:
      enabled: true
      components:
        web-app:
          enabled: true
          values:
            workloads:
              web:
                image:
                  repository: docker.io/library/nginx
                  tag: "1.28.0-alpine"
                containerPort: 80
                servicePort: 8080
                probes:
                  readiness: /
```

Use `opsd modules sync demo.yaml` followed by
`opsd render manifest demo.yaml --output preview --include-platform`.
The chart version and source digest are pinned alongside the module commit.
Review `layers/40-applications/workloads.yaml` and the dependency list in
the same directory. With GitOps, the existing `opsd-applications` Application
reconciles this file. Without GitOps the file can be applied directly.

| Workload input | Meaning |
| --- | --- |
| `namespace` | Existing target namespace, default `default`. |
| `image` | Repository including the registry and one explicit tag or SHA-256 digest. |
| `containerPort`, `servicePort` | Required container TCP port and optional Service port, default 80. |
| `replicaCount` | Positive replica count, default 1. |
| `imagePullSecrets` | Names of existing registry Secrets in the target namespace. |
| `env` | Map of variable names to plain strings, `secretKeyRef` or `configMapKeyRef`. Each reference requires `name` and `key`. |
| `probes` | Optional HTTP paths for `readiness` and `liveness`. Default TCP readiness. |
| `resources` | Optional CPU and memory requests and limits as strings. |
| `storage` | An `existingClaim` and `mountPath`. The chart mounts the data subdirectory with a single replica and Recreate updates. |
| `gateway` | Omit for cluster-only access. Select `public` or `private` for one HTTPS route per configured Gateway profile with an exact hostname. |

Use Secret references for sensitive values. Plain strings are committed to
generated output and included in the Exit Pack. Provision referenced objects
separately before rollout. The source checkout includes four local render
examples and deployment prerequisites in `examples/applications/`.

#### Example layer plan

```yaml
layers:
  bootstrap:
    enabled: true
  infrastructure:
    enabled: true
  monitoring:
    enabled: false
  tools:
    enabled: false
  applications:
    enabled: false
```

## Section Shapes

### `compute_groups`

```yaml
compute_groups:
  - id: api-public
    type: vm
    role: api
    replicas: 2
    profile: s-1vcpu-1gb
    image: ubuntu-24-04-x64
    port: 8080
    attach_to:
      - lb-public
    links:
      - db-main
      - cache-main
    network:
      vpc: shared
      firewall: public
    exposure:
      public: true
      ports: [8080]
      dns:
        enabled: true
        domain: example.com
        record: api
        target_ref: bastion-1
        records:
          - type: MX
            name: "@"
            value: mail.example.com
            priority: 10
          - type: A
            name: mail
            value: 203.0.113.10
            ttl: 300
    delivery:
      mode: bootstrap
      source:
        mode: image
        image:
          registry: dockerhub
          repository: nginx
          tag: latest
    metadata:
      tags: []
      labels: {}
```

For Kubernetes compute groups, `config` exposes cluster and node-pool settings:

```yaml
compute_groups:
  - id: primary
    type: cluster
    role: cluster
    replicas: 3
    profile: s-2vcpu-4gb
    config:
      kubernetes_version: latest
      node_pool_name: default
      node_size: s-2vcpu-4gb
      node_count: 3
      node_auto_scale: false
      ha: true
      create_vpc: true
```

Supported fields include Kubernetes version, upgrade and HA flags, VPC settings,
node-pool sizing and autoscaling, tags, labels and maintenance settings.

For DigitalOcean VPC-native networking, set `cluster_subnet` and
`service_subnet` together. Use RFC 1918 IPv4 network addresses with numeric
prefixes, such as `10.240.0.0/16`. These networks and any explicit
`vpc_ip_range` must be disjoint. OPSd checks the pair even when Gateway API
is disabled. Without Gateway API you may omit both subnets.

The DOKS-managed Gateway API baseline requires an explicit Kubernetes version
of 1.33 or later and both VPC-native subnet fields. Enable the component under
`spec.layers.infrastructure` to have OPSd validate those prerequisites before
platform resources are rendered:

```yaml
spec:
  compute_groups:
    - id: primary
      type: cluster
      role: cluster
      replicas: 1
      profile: s-2vcpu-4gb
      config:
        kubernetes_version: 1.33.1-do.0
        cluster_subnet: 10.240.0.0/16
        service_subnet: 10.241.0.0/19
  layers:
    infrastructure:
      enabled: true
      components:
        gateway-api:
          enabled: true
          values:
            public:
              enabled: true
            private:
              enabled: false
```

The example subnet ranges must also be checked against the team's existing VPC
and VPC-native cluster ranges before use. DOKS supplies the Cilium
`GatewayClass` named `cilium` and manages the Gateway API CRDs; OPSd does not
install a Gateway controller or CRDs. Public and private Gateway profiles are
independently disabled by default. Enabling the public profile generates an
external Gateway; enabling the private profile generates a Gateway annotated
to request an internal DigitalOcean Load Balancer. No Gateway or Load Balancer
is generated while both profiles are disabled. The generated manifests are
placed under `layers/10-infrastructure/gateways/` for the configured GitOps
repository. Profiles may remain HTTP-only or request a certificate by setting
`hostname`. When a hostname is set, OPSd adds an HTTPS listener, a cert-manager
`Certificate`, a DigitalOcean DNS-01 `ClusterIssuer`, and an Argo CD
Application for cert-manager pinned to its upstream chart version.

```yaml
gateway-api:
  enabled: true
  values:
    acme:
      email: platform@example.com
      server: staging # Optional: production is the default.
      dns_token_secret_name: digitalocean-dns # Optional.
    public:
      enabled: true
      hostname: app.example.com
      tls_secret_name: app-example-com-tls # Optional.
```

Before syncing the generated layer, ensure the domain's authoritative DNS zone
is hosted by DigitalOcean and create a Kubernetes Secret containing a
DigitalOcean API token with DNS write access in the `cert-manager` namespace
(the cert-manager Cluster Resource Namespace):

```sh
kubectl create namespace cert-manager
kubectl -n cert-manager create secret generic digitalocean-dns \
  --from-literal=access-token="$DIGITALOCEAN_DNS_TOKEN"
```

The default Secret name is `digitalocean-dns` and the required key is
`access-token`; set `acme.dns_token_secret_name` to use another name. Keep the
token outside the manifest and generated repository. Start with the Let's
Encrypt staging directory for test domains and change `server` to `production`
once DNS validation succeeds. A public Gateway hostname also needs its address
record to point to the load balancer; ExternalDNS automation is configured
separately.

### DigitalOcean ExternalDNS

Enable ExternalDNS separately under the infrastructure layer and scope it to
the DigitalOcean DNS zones and ownership ID for this cluster:

```yaml
external-dns:
  enabled: true
  values:
    domain_filters: [example.com]
    txt_owner_id: production-cluster
    token_secret_name: digitalocean-dns # Optional; this is the default.
    policy: upsert-only # Optional; this is the default.
```

OPSd generates an Argo CD Application for the pinned ExternalDNS chart and a
DigitalOcean webhook sidecar. Before syncing it, create a Secret in the
`external-dns` namespace with key `access-token` (the token must have DNS write
access):

```sh
kubectl create namespace external-dns
kubectl -n external-dns create secret generic digitalocean-dns \
  --from-literal=access-token="$DIGITALOCEAN_DNS_TOKEN"
```

The default policy is `upsert-only`: ExternalDNS can create and update records,
but will not remove them when a route or Service disappears. TXT registry
records track ownership; use a unique `txt_owner_id` for every cluster and keep
`domain_filters` limited to zones it may manage. `sync` is available when
automatic deletion is intended.

ExternalDNS reads `HTTPRoute` and `Service` resources. Add the
`external-dns.kubernetes.io/hostname` annotation to each route or Service that
should publish a name. For an `HTTPRoute`, the record target comes from the
parent Gateway's status address; a Gateway listener hostname by itself does
not create a DNS record. The selected provider is the community
[`external-dns-digitalocean-webhook`](https://github.com/amoniacou/external-dns-digitalocean-webhook),
which is actively releasing but is not maintained or endorsed by the
ExternalDNS project. Pinning its release and limiting domains reduces
operational risk, but does not remove the need to review upstream changes.

For example, put the hostname annotation on the route:

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: app
  annotations:
    external-dns.kubernetes.io/hostname: app.example.com
spec:
  parentRefs:
    - name: public
      namespace: default
  hostnames: [app.example.com]
```

### External Secrets Operator

Enable External Secrets Operator in the infrastructure layer to render an
Argo CD Application for the pinned chart and its CRDs:

```yaml
layers:
  infrastructure:
    enabled: true
    components:
      external-secrets:
        enabled: true
```

OPSd installs the operator but does not create a `SecretStore`, remote secret,
or backend credential. Add the `SecretStore` and `ExternalSecret` resources to
your GitOps source. For the experimental DigitalOcean Secrets Manager webhook
path, including manual token bootstrap and its API limitations, follow the
[External Secrets module integration guide](https://github.com/opsd-io/modules-kubernetes/blob/main/modules/infrastructure/external-secrets/README.md).
Do not put bootstrap tokens in the OPSd manifest. SOPS-encrypted Kubernetes
Secret manifests remain an optional alternative when the experimental webhook
path is unsuitable.

### Per-resource destroy protection

The DigitalOcean Kubernetes foundation supports opt-in protection for the
primary DOKS compute group and individual PostgreSQL and MySQL databases.
For each protected database this covers both the managed cluster and the
application database. Users and firewall rules are outside this policy.

```yaml
databases:
  - id: db-main
    engine: postgres
    profile: db-s-1vcpu-1gb
    lifecycle:
      prevent_destroy: true
```

Set the same lifecycle mapping on the first cluster in `spec.compute_groups`
to protect DOKS. Omitted and false flags select the original modules. Other
resources reject true. OPSd refuses to remove a protected entry through the
CLI. To opt out, explicitly set the flag to false and review that change
before removing the entry.

Use a provider revision that ships the requested
[`modules/protected-v1` variants](https://github.com/opsd-io/modules-digitalocean/tree/main/modules/protected-v1).
Older locks and incomplete variants fail validation before render. Update
your module pin deliberately and review the lock diff. For synchronized
workspaces use `opsd modules sync --update` with the compatible revision.
Run init again after the source changes. The module labels and resource
addresses stay the same. Check the plan for unexpected changes.

#### Verify the saved plan in CI

Terraform and OpenTofu block deletion and replacement while the protected
resource block is present. Removing the entire module or editing the manifest
by hand can remove the rule too. Use an independent required check on the
saved plan, including when a resource disappears from the manifest.

```sh
set -eu
umask 077
tofu plan -input=false -out=review.tfplan
tofu show -json review.tfplan > review.json
opsd verify plan review.json
```

Use the same engine for both steps. Terraform supports the same commands.
Stop on any error. The verifier rejects deletes and replacements even for
resources without a protection flag. Require a separate approval process for
intentional destruction. Execute only the exact reviewed binary plan. Keep
both files private because they may contain sensitive values.

This lifecycle rule cannot stop deletion through the DigitalOcean API or
control panel. Omit [database:delete](https://docs.digitalocean.com/reference/api/scopes/database/delete/)
and [kubernetes:delete](https://docs.digitalocean.com/reference/api/scopes/kubernetes/delete/)
from routine CI tokens. Keep elevated access separate. OPSd does not change
account permissions.

### `nodes`

```yaml
nodes:
  - id: bastion-1
    type: vm
    role: bastion
    profile: s-1vcpu-1gb
    image: ubuntu-24-04-x64
    network:
      vpc: shared
      firewall: public
    exposure:
      public: true
      ports: [22]
      reserved_ip: true
```

For droplet nodes, `exposure.reserved_ip: true` allocates a stable public
DigitalOcean Reserved IP and requires `exposure.public: true`. Public droplet
resources require a nonempty `exposure.ports` list. The workload `port` and
each entry in `exposure.ports` must be integers from 1 through 65535.

### `delivery.bootstrap.user_data`

Droplet bootstrap can pass a small raw cloud-init document to the provider.
This is useful for minimal first-boot provisioning while keeping SSH key
injection in `bootstrap.ssh_keys`:

```yaml
delivery:
  mode: bootstrap
  source:
    mode: external
  bootstrap:
    # Linux user created by cloud-init for Ansible and other provisioning tools.
    cloud_init_user: opsd
    # Existing DigitalOcean SSH key ID or fingerprint, passed to the droplet resource.
    ssh_keys:
      - your-ssh-key-id
    # Actual public key material installed in opsd's ~/.ssh/authorized_keys.
    ssh_authorized_keys:
      - ssh-ed25519 AAAA... opsd@example
    # Optional raw cloud-config merged with the generated opsd user setup.
    user_data: |
      #cloud-config
      packages:
        - curl
      runcmd:
        - [bash, -lc, "echo provisioned > /etc/opsd-provisioned"]
```

`ssh_keys` are DigitalOcean key IDs or fingerprints used by the provider.
`ssh_authorized_keys` are the actual public key strings installed for
`cloud_init_user`. When `user_data` is present, OPSd adds that user to the
cloud-config document instead of dropping the SSH configuration.

### `compute_groups` vs `nodes`

The manifest distinguishes between replicated workload groups and singleton
machines.

#### `compute_groups`

`compute_groups` represent sets of identical compute instances that serve the
same runtime role.

A compute group is used when:

- all instances run the same workload role
- all instances share the same profile, image, delivery model, and dependency links
- the main difference is the replica count
- the group may optionally sit behind a shared load balancer

Examples:

- three CMS web nodes behind a public load balancer
- two API nodes serving the same application
- four worker nodes processing the same queue

In this model:

- `id` identifies the logical workload group
- `replicas` defines how many identical instances belong to that group
- the group is the unit of scaling, attachment, and role definition

#### `nodes`

`nodes` represent singleton machines that should be modeled individually rather
than as part of a replicated group.

A node is used when:

- the machine has a unique purpose
- it should exist as exactly one instance
- it is managed independently from horizontally scaled workloads

Examples:

- bastion host
- migration host
- cron host
- ad hoc utility VM
- dedicated admin box

In this model:

- each node is a single explicitly named machine
- nodes do not use `replicas` as the primary scaling mechanism
- nodes are intended for special-purpose infrastructure, not horizontally scaled application tiers

#### Practical Rule

Use `compute_groups` for repeated copies of the same workload.

Use `nodes` for one-off machines with a distinct operational role.

For example:

- a CMS served by three identical VMs should be modeled as one `compute_group` with `replicas: 3`
- a bastion host in the same environment should be modeled separately in `nodes`

### `databases`

```yaml
databases:
  - id: db-main
    engine: postgres
    profile: db-s-1vcpu-1gb
    version: "16"
    config:
      # Provider-specific database options with stable OPSd defaults.
      node_count: 2
      database_name: app
      app_user_name: app
```

`config` is optional for PostgreSQL and MySQL databases. Supported fields are `node_count`, `database_name`, and `app_user_name`; omitted fields keep their existing defaults.

### `caches`

```yaml
caches:
  - id: cache-main
    engine: valkey
    profile: db-s-1vcpu-1gb
    config:
      # Optional Valkey-specific settings.
      node_count: 2
      eviction_policy: allkeys-lru
```

`config` is optional for Redis caches. Supported fields are `node_count` and `eviction_policy`; omitted fields keep their existing defaults.

### `load_balancers`

Listener and target ports must be integers from 1 through 65535 in both
the single-rule form and `forwarding_rules`.

```yaml
load_balancers:
  - id: lb-public
    visibility: public
    tls:
      certificate:
        mode: managed
        name: example-com
        domains:
          - example.com
    forwarding_rules:
      - entry_protocol: http
        entry_port: 80
        target_protocol: http
        target_port: 8080
      - entry_protocol: https
        entry_port: 443
        target_protocol: http
        target_port: 8080
      - entry_protocol: tcp
        entry_port: 5432
        target_protocol: tcp
        target_port: 5432
      - entry_protocol: udp
        entry_port: 51820
        target_protocol: udp
        target_port: 51820
    dns:
      enabled: true
      domain: example.com
      record: api
      records:
        - type: MX
          name: "@"
          value: mail.example.com
          priority: 10
        - type: A
          name: mail
          value: 203.0.113.10
          ttl: 300

  - id: lb-internal
    visibility: private
    protocol: http
    port: 8080
    target_port: 8080
```

Forwarding rules support `http`, `https`, `tcp`, and `udp`. TCP and UDP rules use transport-level healthchecks and do not set an HTTP healthcheck path.

### `policies`

```yaml
policies:
  drift_detection: strict
  managed_output: true
```

With `managed_output: true`, a successful render writes `.opsd-managed.json`
with SHA-256 digests of the generated files. Keep this editable local baseline
with the output when moving it. Terraform, OpenTofu and GitOps tools do not
require it. It cannot prove authenticity if someone also edits the baseline.

Run `opsd diff <directory>` offline to list modified and missing files and
new unmanaged paths. Symlinks are reported without reading their targets.
Add `--manifest <manifest.yaml>` to check the source manifest and its
[effective module lock](#blueprint-lookup-and-defaults) separately. Input changes indicate that a new render may be
needed. The command never rewrites files or queries live infrastructure.

Exit code 0 means no managed differences. Code 1 means changed or missing
managed files, changed inputs, or any extra files in strict mode. Outside
strict mode extra paths are informational. Code 2 means comparison was
unavailable, including older renders, invalid baselines and renders made
without `managed_output: true`. Render to a fresh directory to establish
a baseline. Keep rendered files and their digests private.

### `object_storage`

```yaml
object_storage:
  - id: assets-main
    profile: standard
    visibility: private
    config:
      # Optional Spaces access and lifecycle settings.
      acl: private
      force_destroy: false
      versioning_enabled: true
```

`config` is optional for object storage. Supported fields are `acl` (`private` or `public-read`), `force_destroy`, and `versioning_enabled`.

### `cdn_endpoints`

```yaml
cdn_endpoints:
  - id: cdn-public
    origin: assets-main
    visibility: public
    config:
      # Optional CDN provider settings.
      ttl: 7200
      custom_domain: cdn.example.com
      certificate_name: example-com
    dns:
      enabled: true
      domain: example.com
      record: assets
      records:
        - type: MX
          name: "@"
          value: mail.example.com
          priority: 10
        - type: A
          name: mail
          value: 203.0.113.10
          ttl: 300
```

`config` is optional for public CDN endpoints. Supported fields are `ttl`, `custom_domain`, and `certificate_name`; omitted fields keep their existing defaults.

## Field Semantics

### `id`

Stable identifier for an object within its section.

`id` is the logical handle used for:

- dependency links
- load balancer attachment
- per-resource edits
- stable mapping from manifest objects to generated output

All CLI resource identifiers should refer to manifest `id` values, not to
provider-native ids, Terraform state addresses, or runtime API object ids.

For example:

- `opsd remove load-balancer cms-public` refers to `load_balancers[].id == cms-public`
- `opsd resize database db-main --profile ...` refers to `databases[].id == db-main`

This keeps CLI operations anchored to the manifest as the source of truth rather
than to provider-specific runtime identifiers.

### `role`

Human-meaningful intent of a compute group or singleton node.

Examples:

- `api`
- `frontend`
- `worker`
- `bastion`
- `cms`

`role` is primarily descriptive and operational.

It helps distinguish workload purpose such as:

- web tier
- API tier
- worker tier
- bastion
- migration host

### `replicas`

`replicas` defines how many identical instances belong to a `compute_group`. For DOKS workers, see [fixed pools and autoscaling](#what-you-can-change-on-digitalocean-kubernetes).

Use `replicas` when:

- the instances are operationally the same
- they share the same role, profile, image, and delivery model
- they scale as one logical group

Do not model repeated copies of the same workload as separate `nodes`.

### `profile`

Provider-facing size or class identifier used by the renderer.

### `attach_to`

Declares that a compute group should be attached to one or more named load
balancers.

`attach_to` describes serving topology, not application dependency.

It answers the question:

"Through which load balancer does traffic reach this workload?"

Typical examples:

- a public web tier attached to a public load balancer
- an internal API tier attached to a private load balancer

`attach_to` should reference valid ids from `spec.load_balancers`.

### `links`

A simple list of object ids describing runtime dependencies.

`links` are intended to describe backing services and supporting resources used
by a workload.

They answer the question:

"What backing resources does this workload use?"

Initial intended meaning:

- this compute object consumes or depends on the linked object

Examples:

- app group -> database
- app group -> cache
- CMS -> object storage
- worker -> messaging service

This field is intentionally lightweight and may later evolve into richer link
objects if needed.

`links` and `attach_to` are not interchangeable:

- use `links` for backing services and supporting resources
- use `attach_to` for ingress and traffic distribution infrastructure

### `enabled`

`enabled` should be used only for optional resources that may logically exist as
part of the environment model but be switched on or off by product-supported
workflow.

Good uses of `enabled` include:

- optional cache
- optional object storage
- optional CDN endpoint
- optional messaging service

Avoid using `enabled` as a blanket replacement for resource presence.

For resources that are naturally modeled as a list of distinct objects, adding
or removing the object is usually clearer than keeping a disabled entry.

Practical rule:

- use `enabled` for optional singleton-style add-ons
- use list add/remove for naturally plural resource types

### `visibility`

Used by `load_balancers` to distinguish:

- `public`
- `private`

### `network.firewall`

Represents a named firewall policy or a simple firewall mode reference.

The first phase assumes a lightweight policy model rather than a fully
described firewall resource graph.

## Example

This generic VM example illustrates the schema. For a deployable DOKS starting point, use the [Kubernetes manifest](../examples/kubernetes-environment.yaml).

The following is a schema-level example showing how optional resources are
represented. It is not the minimal `kubernetes-foundation` starter manifest;
only the resource combinations implemented by the selected composer stack can
be rendered.

```yaml
apiVersion: opsd.io/v2alpha1
kind: Environment

metadata:
  name: acme-platform
  environment: production
  region: fra1
  tags:
    - opsd
    - production
  labels:
    owner: platform-team
    cost_center: engineering

spec:
  provider: digitalocean

  origin:
    blueprint: droplet-single
    variant: vm
    family: droplet
    stack: droplet-managed-postgres
    modules:
      repo: https://github.com/opsd-io/modules-digitalocean.git
      version: v0.3.0
      commit: 43831065adb68e6a4464da1d7686e5fb89c974ae

  defaults:
    project: acme-platform
    network: shared
    dns_zone: example.com

  compute_groups:
    - id: api-public
      type: vm
      role: api
      replicas: 2
      profile: s-1vcpu-1gb
      image: ubuntu-24-04-x64
      port: 8080
      attach_to:
        - lb-public
      links:
        - db-main
        - cache-main
      network:
        vpc: shared
        firewall: public
      delivery:
        mode: bootstrap
        source:
          mode: image
          image:
            registry: dockerhub
            repository: nginx
            tag: latest
      metadata:
        tags:
          - public
        labels:
          tier: web

  nodes:
    - id: bastion-1
      type: vm
      role: bastion
      profile: s-1vcpu-1gb
      image: ubuntu-24-04-x64
      network:
        vpc: shared
        firewall: public
      exposure:
        public: true
        ports: [22]

  databases:
    - id: db-main
      engine: postgres
      profile: db-s-1vcpu-1gb
      version: "16"

  caches:
    - id: cache-main
      engine: valkey
      profile: db-s-1vcpu-1gb

  load_balancers:
    - id: lb-public
      visibility: public
      protocol: http
      port: 80
      target_port: 8080
      dns:
        enabled: true
        domain: example.com
        record: api

    - id: lb-internal
      visibility: private
      protocol: http
      port: 8080
      target_port: 8080

  object_storage: []
  cdn_endpoints: []

  security:
    egress:
      preset: web

  policies:
    drift_detection: strict
    managed_output: true
```

## Relationship To Blueprints

In `v2alpha1`, a blueprint is still responsible for giving the user a
predefined starting point.

That blueprint is expected to initialize:

- one or more `compute_groups`
- optional `nodes`
- optional `databases`
- optional `caches`
- optional `load_balancers`
- `origin` metadata

After initialization, the manifest becomes the source of truth and may evolve
independently of the original blueprint defaults.

## What v2alpha1 Does Not Try To Solve Yet

This version does not yet try to define:

- a full generic infrastructure graph DSL
- arbitrary resource kinds
- full reverse import from rendered or cloud state back into manifest
- every possible cross-cloud service category
- automated migration from older manifest experiments

The goal of `v2alpha1` is to define a practical, evolvable manifest model that
extends the current blueprint bootstrap flow into a longer-lived infrastructure
workflow.
