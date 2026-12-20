# Quickstart

Generate a DigitalOcean Kubernetes (DOKS) project, review the effect of adding
a worker and take the files with you. The preview requires Bash or Zsh, Git, standard
Unix tools and access to public GitHub repositories and release downloads. No DigitalOcean
account, application image or cluster is needed.

[Install CLI 0.4.1](./install.md) and check that `opsd version` prints
`0.4.1`. Use a fresh terminal for the example. The first block pins the
DigitalOcean modules to v0.3.0 for this session. Close the terminal when
done to avoid overriding module selection in another project.
See [DOKS fit and costs](https://opsd.io/docs/releases/0.4.1/doks-evaluation)
for the assumptions behind this configuration.

## 1. Choose a workspace and profile

Run these blocks in one Bash or Zsh session. Local validation, rendering
and export work without a DigitalOcean API token or Kubernetes access.
The temporary directory keeps this exercise separate from your projects.
Press Enter to accept `digitalocean` and `fra1`. In CLI 0.4.1, leave the API
token blank. This checkout asks only for the provider and region. You can
skip the deployment instructions printed after saving the profile.

```bash
export OPSD_MODULES_DIGITALOCEAN_REF=v0.3.0
export OPSD_WORKSPACE_ROOT="$(mktemp -d)"
cd "$OPSD_WORKSPACE_ROOT"
opsd config profile create work
opsd config profile use work
opsd config profile current
```

Expect `Current profile: work`. Keep this workspace for the local demo only.
**Do not provision from this temporary directory.** Recreate the project
in a durable private workspace and protect its state before any cloud changes.

## 2. Inspect the blueprint

OPSd downloads public DigitalOcean modules from GitHub on first use.

```bash
opsd list blueprints
opsd describe blueprint kubernetes-foundation
```

## 3. Create the manifest

Keep one YAML document per manifest file and use each key only once within
its mapping. To compare variants, save them in separate files. If validation
reports a second document or a duplicate key, split the documents or resolve
the duplicate before editing the manifest with the CLI.

```bash
opsd init blueprint kubernetes-foundation demo.yaml --variant kubernetes
```

## 4. Validate and render locally

```bash
opsd validate manifest demo.yaml
opsd render manifest demo.yaml --output live
grep -E 'node_(count|size|auto_scale)' live/opsd.auto.tfvars
cat live/opsd.lock.yaml
```

**The preview is complete.** Stop here if you only want to inspect the files.
Look for `Local preview complete`. Nothing has been provisioned.
The first apply can create billable resources. For a real deployment, use
a durable workspace, protect state, supply credentials and review the plan
and costs. Confirm the target Kubernetes context before installing Argo CD.
See the [deployment walkthrough](https://opsd.io/docs/releases/0.4.1/kubernetes-deployment).

Under `$OPSD_WORKSPACE_ROOT`, `demo.yaml` is your input,
`live/main.tf` describes the infrastructure and `live/opsd.lock.yaml` records
the module release and full commit under `provider_modules`. Keep the adjacent
`opsd.lock.yaml` with the source manifest. Check these values for the 0.4.1 example.

| File | What to check |
| --- | --- |
| `demo.yaml` | Region `fra1`, group `cluster`, one fixed worker |
| `live/opsd.lock.yaml` | CLI `0.4.1`, provider modules `v0.3.0`, commit starting with `43831065` |
| `live/main.tf` | Project, VPC and Kubernetes module blocks |
| `live/opsd.auto.tfvars` | `node_count = 1` and `node_size = "s-2vcpu-4gb"` |

This checks the manifest and renders the foundation. For GitOps or public
HTTPS, follow the [platform checks in Setup](./setup.md#4-render-the-optional-platform).
Check `Skipped` even on exit 0. Run online validation before
`--platform --offline`. CLI 0.4.1 bundles the Gateway schema. A schema
check cannot confirm that a live controller will serve the route.

## Compare one worker with two

Continue from step 4 with the generated single-pool example. Copy the manifest
and scale the `cluster` group on the copy. This updates both `replicas` and
`spec.compute_groups[0].config.node_count`. Leave
`node_auto_scale: false` and the worker size unchanged.

```bash
cd "$OPSD_WORKSPACE_ROOT"
cp demo.yaml two-nodes.yaml
opsd scale compute-group two-nodes.yaml cluster --replicas 2
opsd validate manifest two-nodes.yaml
opsd render manifest two-nodes.yaml --output two-nodes
diff -u live/opsd.auto.tfvars two-nodes/opsd.auto.tfvars || test "$?" -eq 1
```

The original `demo.yaml` still describes one worker. On the copy, both
`replicas` and `config.node_count` should be 2. If validation reports a
count mismatch, stop and check the CLI version, group ID and both fields.
Expect one changed line in the variables file.

```diff
 node_size       = "s-2vcpu-4gb"
-node_count      = 1
+node_count      = 2
 node_auto_scale = false
```

`diff` returns 1 for differences, 0 for identical files and a higher status
for errors. The last command accepts the expected difference. If you see no
change, check the count in `two-nodes.yaml` and render to a fresh directory.

Use `opsd diff live` to check for edits to a single managed render against
its saved snapshot. It cannot compare two output directories or detect
changes in a live cluster.

## Validate an Exit Pack without OPSd

Export the two-worker project. The archive is a portable copy of the
configuration. Inspect `HANDOFF.md` and the files before sharing them.

```bash
cd "$OPSD_WORKSPACE_ROOT"
opsd export exit-pack two-nodes --output handoff.tar.gz
```

**OpenTofu is first needed here.** On a machine with Git, tar and OpenTofu
1.11 or newer, run the following from the directory containing the archive.
This works without OPSd. Initialization downloads the locked module sources
from GitHub and the provider from the registry unless available locally.

```bash
handoff="$(mktemp -d)"
tar -xzf handoff.tar.gz -C "$handoff"
(
  cd "$handoff/exit-pack" &&
  tofu init -backend=false -input=false &&
  tofu validate
)
```

Expect `Success! The configuration is valid.` This checks configuration only.
The [Exit Pack](../exit-pack.md) excludes local state, caches, kubeconfig
and environment files. Review manifests and variables for sensitive values.
Transfer credentials separately. For an existing cluster, reconnect the
original backend, workspace and state before any plan or apply.

**Your local trial is complete.** Keep the archive and any files you need
outside the temporary directory. For optional Argo CD output and platform
checks, follow [Setup](./setup.md).
For MCP, check [host compatibility](../reference/mcp-hosts.md).
