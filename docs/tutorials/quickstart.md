# Quickstart

Generate a DigitalOcean Kubernetes (DOKS) project on your laptop. You will
inspect the cluster, its network and the pinned module versions. The preview requires Bash or Zsh, Git, standard
Unix tools and access to public GitHub repositories and release downloads. No DigitalOcean
account, application image or cluster is needed.

[Install CLI 0.5.0](./install.md) and check that `opsd version` prints
`0.5.0`. Use a fresh terminal for the example. The first block pins the
DigitalOcean modules to v0.3.0 for this session. Close the terminal when
done to avoid overriding module selection in another project.
See [DOKS fit and costs](https://opsd.io/docs/releases/0.5.0/doks-evaluation)
for the assumptions behind this configuration.

## 1. Choose a workspace and profile

Run these blocks in one Bash or Zsh session. Local validation and rendering
work without a DigitalOcean API token or Kubernetes access.
The temporary directory keeps this exercise separate from your projects.
Press Enter to accept `digitalocean` and `fra1`. OPSd asks only for the provider and region. You can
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

**Your local project is ready.**
Look for `Local preview complete`. Nothing has been provisioned.
The first apply can create billable resources. For a real deployment, use
a durable workspace, protect state, supply credentials and review the plan
and costs. Confirm the target Kubernetes context before installing Argo CD.
See the [deployment walkthrough](https://opsd.io/docs/releases/0.5.0/kubernetes-deployment).

Under `$OPSD_WORKSPACE_ROOT`, `demo.yaml` is your input,
`live/main.tf` describes the infrastructure and `live/opsd.lock.yaml` records
the module release and full commit under `provider_modules`. Keep the adjacent
`opsd.lock.yaml` with the source manifest. Check these values for the 0.5.0 example.

| File | What to check |
| --- | --- |
| `demo.yaml` | Region `fra1`, group `cluster`, one fixed worker |
| `live/opsd.lock.yaml` | CLI `0.5.0`, provider modules `v0.3.0`, commit starting with `43831065` |
| `live/main.tf` | Project, VPC and Kubernetes module blocks |
| `live/opsd.auto.tfvars` | `node_count = 1` and `node_size = "s-2vcpu-4gb"` |

## Where to go next

Keep this terminal open for any local follow-up. Choose the task you need.

- [Add PostgreSQL for orders](../how-to/add-postgresql.md).
- <a id="compare-one-worker-with-two"></a>[Compare worker counts](../how-to/scale-workers.md).
- [Export the project](../how-to/exit-pack.md).
- <a id="validate-an-exit-pack-without-opsd"></a>[Validate the archive without OPSd](../how-to/validate-exit-pack.md).
- [Understand the manifest, generated code and state](../concepts/project-ownership.md).
- For optional GitOps and HTTPS, see [Setup](../how-to/setup.md#4-render-the-optional-platform).
  Run online validation before `--platform --offline` and check `Skipped` even on exit 0.
- For MCP, check [host compatibility](../reference/mcp-hosts.md).
