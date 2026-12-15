# Quickstart

This is the shortest supported path from install to a rendered environment.

For the canonical setup walkthrough, see [Setup](./setup.md).

## 1. Create Or Select A Profile

Use the installed `opsd` on your `PATH`. From a checkout (Ruby `3.4.10`) or
an extracted bundle, use the absolute path to its `bin/opsd` instead. For
this cloud-free walkthrough, accept the default provider and region, leave the
API token blank, and use the CLI's default DigitalOcean module selection.

```bash
export OPSD_WORKSPACE_ROOT="$(mktemp -d)"
opsd config profile create work
opsd config profile use work
```

If you already have a profile, use `opsd config profile current` to verify it.

## 2. Inspect The Catalog

```bash
OPSD_PROFILE=work opsd list blueprints
OPSD_PROFILE=work opsd describe blueprint kubernetes-foundation
```

## 3. Initialize A Manifest

```bash
OPSD_PROFILE=work opsd init blueprint kubernetes-foundation "$OPSD_WORKSPACE_ROOT/demo.yaml" --variant kubernetes
```

## 4. Validate And Render

```bash
OPSD_PROFILE=work opsd validate manifest "$OPSD_WORKSPACE_ROOT/demo.yaml"
OPSD_PROFILE=work opsd render manifest "$OPSD_WORKSPACE_ROOT/demo.yaml" --output "$OPSD_WORKSPACE_ROOT/live"
```

Inspect `live/main.tf` to see the rendered configuration and
`live/opsd.lock.yaml` for the CLI and module versions.

## Optional: Render The Kubernetes Platform

The initialized manifest has placeholder GitOps input. For a reproducible
cloud-free check, use the shipped example, synchronize its module and chart
sources, then render to a fresh directory. Git, Helm, Terraform, OpenTofu and
kubeconform must be available in `PATH`. Set `OPSD_APP_ROOT` to the absolute
checkout or bundle directory if it is unset after installation.

```bash
cp "$OPSD_APP_ROOT/examples/kubernetes-environment.yaml" "$OPSD_WORKSPACE_ROOT/platform-demo.yaml"
```

In `platform-demo.yaml`, set `spec.compute_groups[0].config.kubernetes_version`
to a concrete version before platform validation. This walkthrough was tested
with `1.33.0-do.0` (Kubernetes schemas `1.33.0`); the example's `latest` placeholder
cannot select a versioned schema. For actual infrastructure, select a version
supported by your provider.

```bash
OPSD_PROFILE=work opsd modules sync "$OPSD_WORKSPACE_ROOT/platform-demo.yaml"
OPSD_PROFILE=work opsd render manifest "$OPSD_WORKSPACE_ROOT/platform-demo.yaml" --output "$OPSD_WORKSPACE_ROOT/platform" --include-platform
OPSD_PROFILE=work opsd validate manifest "$OPSD_WORKSPACE_ROOT/platform-demo.yaml" --platform
```

Platform validation needs network access the first time so it can cache
Terraform/OpenTofu providers and built-in Kubernetes schemas. Repeat the same
check with `--offline` in the same workspace. Read the `Skipped` count to see
how many resources were left unchecked. CLI 0.3.0 can skip a public Gateway
online and then fail offline. See [offline validation coverage](./setup.md#check-offline-validation-coverage)
for a separate HTTPS example, version-specific results and recovery steps.

## 5. Hand Off To OpenTofu

The following commands check a fresh render locally. For a cluster you
already operate, [review changes with the original state](./review-changes.md)
before planning or applying a change.

```bash
cd "$OPSD_WORKSPACE_ROOT/live"
tofu init -backend=false -input=false
tofu validate
```

To connect through MCP after these CLI checks, follow the
[verified compatibility matrix and connection steps](../reference/mcp-hosts.md).
