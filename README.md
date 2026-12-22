# opsd-cli

<!-- cli-coverage:start -->
[![CLI lines covered 92.4%](https://img.shields.io/badge/CLI%20lines-92.4%25-007c70)](https://github.com/opsd-io/opsd-cli/actions/runs/50807090342/attempts/1)
[![CLI branches covered 74.8%](https://img.shields.io/badge/CLI%20branches-74.8%25-306ca5)](https://github.com/opsd-io/opsd-cli/actions/runs/50807090342/attempts/1)
[CLI 0.5.1 · unit tests · 2026-12-21 UTC](https://github.com/opsd-io/opsd-cli/actions/runs/50807090342/attempts/1) · [source `005043fe`](https://github.com/opsd-io/opsd-cli/commit/005043feb513055a61d453cca155be5e03a0575a)
<!-- cli-coverage:end -->
[Coverage methodology](./CONTRIBUTING.md#cli-unit-coverage)

Generate a DigitalOcean Kubernetes project, review the infrastructure as code
and hand the files to your team. You can try it without a cloud account,
a running cluster or an application image.

[Check DOKS capabilities](https://opsd.io/supported-paths#capabilities)
and [estimate the cost of the example](https://opsd.io/docs/doks-evaluation#worker-costs)
before you grant cloud access.

## Quick start

[Install OPSd](https://opsd.io/docs/installation) and open a new Bash or
Zsh session with Git on your PATH. This example pins the public DigitalOcean
modules for the session. Close the terminal when you finish the example.
Press Enter to accept DigitalOcean and `fra1`. OPSd asks only for the provider and region, then
prints deployment instructions. Never paste a token into OPSd.

For local instructions, see [Setup](./docs/how-to/setup.md)
and [Quickstart](./docs/tutorials/quickstart.md).
The original 0.5.0 archives mistakenly point to 0.4.1. If you have one,
follow the [corrected 0.5.0 installation guide](https://opsd.io/docs/releases/0.5.0/installation).

```bash
export OPSD_MODULES_DIGITALOCEAN_REF=v0.3.0
export OPSD_WORKSPACE_ROOT="$(mktemp -d)"
cd "$OPSD_WORKSPACE_ROOT"
opsd config profile create work
opsd config profile use work
opsd config profile current
opsd init blueprint kubernetes-foundation demo.yaml --variant kubernetes
opsd validate manifest demo.yaml
opsd render manifest demo.yaml --output live
```

Stop at `Rendered stack: live`. Inspect `live/main.tf` for the project,
`live/opsd.auto.tfvars` for the worker count and `live/opsd.lock.yaml` for
DigitalOcean `v0.3.0` at commit `43831065`. Nothing has been provisioned.
The first apply can create billable resources. Keep any deployment in a
separate, durable workspace with a reviewed plan and protected state.

Continue from the [Quickstart](https://opsd.io/docs/quickstart) or choose a task:

- [Add PostgreSQL for orders](./docs/how-to/add-postgresql.md).
- [Compare one worker with two](./docs/how-to/scale-workers.md).
- [Export your project](./docs/how-to/exit-pack.md) and [validate it without OPSd](./docs/how-to/validate-exit-pack.md).

See the [documentation index](./docs/index.md) for concepts and reference material.

## What OPSd generates

The CLI uses provider-owned blueprints together with CLI-owned composer
templates to generate Terraform/OpenTofu projects. Provider modules are
resolved from versioned releases and recorded in `opsd.lock.yaml`, so a
generated environment can be reproduced with the same module commit.

The initial supported provider is DigitalOcean. The primary path is a
Kubernetes foundation with an ordered layer plan and selected platform
components. The CLI can render pinned Argo CD, ExternalDNS, External Secrets,
and cert-manager Helm charts and DOKS Gateway API resources. The optional
monitoring layer adds kube-prometheus-stack, Loki, and Alloy. Application
workloads come from the client GitOps repository. Droplet and Spaces paths
are available where implemented.

For MCP, follow [Use OPSd Through MCP](./docs/how-to/mcp-setup.md)
with either a source checkout or portable bundle.

See the [central OPSd contribution guide](https://github.com/opsd-io/.github/blob/main/CONTRIBUTING.md)
for the required pull request and commit format, local checks, and
release/testing workflow.
