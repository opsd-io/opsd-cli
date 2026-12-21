# Scale a fixed Kubernetes worker pool

Start in the [Quickstart](../tutorials/quickstart.md) workspace with `demo.yaml`
and `live/`. This example uses a fixed DigitalOcean pool with one worker.
Use fresh names for the copy and render. No cloud changes are made. Copy the manifest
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

Before changing a deployed cluster, [review the plan against its existing state](./review-changes.md).
To share the local result, [export the two-worker render](./exit-pack.md).
