# Review a change to an existing DOKS environment

Use this procedure when a team already operates the cluster. The example
changes a fixed worker pool from one to two workers. For an application
image or workload change, use the GitOps repository watched by Argo CD.
Changing the worker pool is an infrastructure change and needs a reviewed
OpenTofu plan.

## Establish ownership

Before changing anything, identify the DigitalOcean account, project,
region, cluster ID, last applied revision, backend, state key and OpenTofu
workspace. Check those details against the team's deployment record. Pause
other writers during the change. Verify state versioning or make a private
backup with the backend owner. Keep state locking enabled.

- Commit the source manifest, adjacent `opsd.lock.yaml`, reviewed backend
  configuration without secrets, and the team's provider lock
  `.terraform.lock.hcl`. Store the provider lock outside disposable renders
  so it can be restored before initialization. Pin CLI and OpenTofu versions.
- Supply `TF_VAR_digitalocean_token` and backend credentials through the
  team's secret store or CI runner. Leave state, backups, plans, plan JSON,
  local CLI configuration, `.terraform/` and credentials out of Git.
- Keep the original render, deployment record, local overrides and user
  files intact. Use a fresh directory for each proposed revision. A new
  render does not transfer state, credentials or manual changes.

## Compare the two renders

From the workspace, inspect the existing render before editing the source.

```bash
cd "$OPSD_WORKSPACE_ROOT"
opsd config profile current
opsd diff live --manifest demo.yaml
```

Exit 0 means the configured local checks passed. Exit 1 requires review.
In strict mode even the working directory and provider lock from `tofu init`
cause exit 1. CLI 0.3.0 reports the individual paths. The updated command
groups ordinary downloads under `working` and shows `provider-lock` separately.
The `input "lock"` line refers to the adjacent OPSd lock or, for nested
manifests without their own lock, the synchronized workspace lock.
Investigate changes after a module sync before continuing. Exit 2 means
the comparison failed. With `--manifest`, duplicate YAML keys or a second
document in the source or lock cause exit 2. File-only comparisons skip
these inputs.
Resolve missing files and reconcile hand edits in the source or a reviewed
team override. Keep unrelated files with their owner.

For this example the group ID is `cluster` and autoscaling is disabled.
On CLI 0.3.0, replace the scale command with a manual edit setting both
`replicas` and `config.node_count` to 2.

```bash
opsd scale compute-group demo.yaml cluster --replicas 2
opsd validate manifest demo.yaml
opsd verify config demo.yaml
opsd render manifest demo.yaml --output candidate
opsd diff candidate --manifest demo.yaml
diff -u live/opsd.auto.tfvars candidate/opsd.auto.tfvars
diff -u live/main.tf candidate/main.tf
```

Expect a clean candidate before initialization. The first file comparison
should show only `node_count` changing from 1 to 2. System `diff` returns 1 for
different files. Explain every additional change, including module sources,
before planning. A failed render leaves the old directory available. Fix
the source, check the destination and retry with an unused path. Never
delete a directory to bypass the overwrite check.

## Reconnect the original state

Restore the reviewed provider lock and backend configuration into the
candidate first. Use the same non-secret backend parameters and input
overrides as the original deployment. The following example assumes the
backend configuration is complete and the provider lock is already present.

- **Remote state.** Use the team's existing backend, state key, access policy
  and locking mechanism. Select the existing workspace after initialization.
  Stop if initialization asks to migrate state or create another workspace.
- **Local state.** Coordinate with the sole state owner. For an existing
  default workspace, configure the local backend in the candidate with the
  absolute path of the original authoritative state file. Keep that file
  and its parent directory in place. If the team uses named workspaces,
  reproduce the existing local backend's `workspace_dir` and workspace.
  Do not start a parallel state history from a copy. Until the team has a
  coordinated backend, only the state owner should execute the plan.

```bash
cd candidate
umask 077
tofu init -input=false -lockfile=readonly
tofu workspace list
```

Select the previously recorded workspace with `tofu workspace select NAME`
if necessary. Replace `NAME` with its exact existing name. Stop if missing.

```bash
tofu workspace show
tofu state list
tofu output -raw cluster_id
```

Confirm the cluster ID matches the deployment record and that state includes
`module.kubernetes.digitalocean_kubernetes_cluster.this`. An empty state or a
different ID is a stop condition. The Quickstart's `-backend=false` check
does not establish this connection.

## Review and apply the exact plan

Run each command only after the previous one succeeds.

```bash
tofu validate
tofu plan -input=false -out=review.tfplan
tofu show -json review.tfplan > review.json
opsd verify plan review.json
tofu show review.tfplan
```

`opsd verify plan` checks resource changes. If present, `complete` must be
the JSON boolean `true` and `errored` must be `false`. A missing
`resource_changes` array blocks verification. An empty array with no output
changes passes. Terraform and OpenTofu can omit the array for output-only
plans. OPSd returns exit 1 with `OPSD-PLAN-INVALID` for plans with output
changes and no resource entries, even if the array is present but empty.
Stop and review the saved plan with `tofu show` or `terraform show`. Keep
the original JSON intact.

Ask a teammate to check the revision, account, state, costs and the intended
node pool change. Stop for unexpected creates, deletion, replacement,
unrelated changes or blocking findings. If the plan fails, resolve the cause
and generate a new plan. Protect both plan files as secrets.

Only the authorized operator should run the following after approval, from
the same candidate directory with the same credentials and state.

```bash
tofu apply -input=false review.tfplan
tofu output -raw cluster_id
tofu plan -input=false -detailed-exitcode
```

Check that the cluster ID is unchanged and that two workers are ready in
the intended DigitalOcean pool. The last command returns 0 for no pending
changes, 2 for a remaining difference and 1 for an error. Record the
applied revision, pins, state location and successful render as the new
baseline. Retain the old render while it holds any authoritative local state.

If apply fails midway, inspect the actual resources and current state with
the state owner. Avoid restoring an old state over newer changes. Resolve
the failure and generate a fresh plan for review. To reverse a completed
change, revert the source change, render again and review a new plan. A
previously saved plan or an old directory cannot safely reverse an apply.
