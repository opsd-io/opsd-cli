<a href="https://opsd.io/">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://opsd.io/logo_white.svg">
    <img src="https://opsd.io/logo_dark.svg" alt="OPSd" width="136" height="44">
  </picture>
</a>

# OPSd CLI

Turn a YAML manifest into a Kubernetes cluster definition, a private
network and optional services. Review the generated Terraform or OpenTofu
files in Git and keep them in your own repository.

[Configure a project](https://opsd.io/configure) · [Watch the demo](https://opsd.io/demo) · [Read the docs](https://opsd.io/docs)

## What you can build

Start with DigitalOcean Kubernetes (DOKS). Scale workers, add managed
PostgreSQL, MySQL or Valkey, and render platform layers for Argo CD,
ExternalDNS, External Secrets and cert-manager. Optional monitoring
includes kube-prometheus-stack, Loki and Alloy.

[Check DOKS capabilities](https://opsd.io/docs/digitalocean/cloud-providers#capabilities)
and [review example costs](https://opsd.io/docs/doks-evaluation#worker-costs)
before you deploy.

## Quick start

[Install OPSd](https://opsd.io/docs/installation) and open a fresh Bash or
Zsh session with Git on your PATH. This local preview needs no cloud
account, running cluster or application image.

The example uses a temporary workspace and pins the DigitalOcean modules
for this session. OPSd asks only for the provider and region. Press Enter
to accept DigitalOcean and `fra1`. Never paste a token into OPSd.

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

Inspect `live/main.tf` for the project, `live/opsd.auto.tfvars` for the
worker count and `live/opsd.lock.yaml` for the DigitalOcean module version
and commit. The provider pin above is independent of the CLI version.

**Nothing has been provisioned.** Save any files you want to keep before
leaving the temporary workspace. Close the shell to clear the example
settings. Use a durable workspace, protected state and a reviewed plan for
a real deployment. Applying the plan can incur cloud charges.

## Next steps

- [Continue the quickstart](https://opsd.io/docs/quickstart) or [review a database change](https://opsd.io/docs/local-preview#postgres).
- [Export your project](./docs/how-to/exit-pack.md) and [validate it without OPSd](./docs/how-to/validate-exit-pack.md).
- [Use OPSd through MCP](./docs/how-to/mcp-setup.md) with a checkout or portable bundle.

## Working from source

The [documentation index](./docs/index.md), [Setup](./docs/how-to/setup.md)
and [Quickstart](./docs/tutorials/quickstart.md) in this checkout include
version-specific test examples. Use the online installation instructions
for the current release. Features on `main` can precede release bundles.
Check the [application example prerequisites](./examples/applications/README.md)
before trying your own image.

See the [contribution guide](https://github.com/opsd-io/.github/blob/main/CONTRIBUTING.md)
for pull requests, local checks and the release process.

### Older installations

The original 0.5.0 archives mistakenly point to 0.4.1. If you have one,
follow the [corrected 0.5.0 installation guide](https://opsd.io/docs/releases/0.5.0/installation).

## Release test coverage

<!-- cli-coverage:start -->
[![CLI lines covered 92.4%](https://img.shields.io/badge/CLI%20lines-92.4%25-007c70)](https://github.com/opsd-io/opsd-cli/actions/runs/50807090342/attempts/1)
[![CLI branches covered 74.8%](https://img.shields.io/badge/CLI%20branches-74.8%25-306ca5)](https://github.com/opsd-io/opsd-cli/actions/runs/50807090342/attempts/1)
[CLI 0.5.1 · unit tests · 2026-12-21 UTC](https://github.com/opsd-io/opsd-cli/actions/runs/50807090342/attempts/1) · [source `005043fe`](https://github.com/opsd-io/opsd-cli/commit/005043feb513055a61d453cca155be5e03a0575a)
<!-- cli-coverage:end -->
[Coverage methodology](./CONTRIBUTING.md#cli-unit-coverage)
