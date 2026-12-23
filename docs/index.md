# OPSd CLI documentation

## Tutorials

Start here to inspect your first project without paying for a cluster.

1. [Install the CLI](./tutorials/install.md) and check the version.
2. [Generate a Kubernetes project](./tutorials/quickstart.md) and inspect the files on your laptop.
3. [Start with an application](./tutorials/application-patterns.md) and review the generated workloads.

## How-to guides

Choose the task that matches the change you want to make.

- [Connect your own container](./how-to/configure-workload.md)
- [Compare development and managed MySQL](./how-to/managed-mysql.md)
- [Setup](./how-to/setup.md) for a workspace or the optional platform
- [Use OPSd through MCP](./how-to/mcp-setup.md)
- [Add PostgreSQL to a Kubernetes project](./how-to/add-postgresql.md)
- [Scale a fixed worker pool](./how-to/scale-workers.md)
- [Review a change to an existing DOKS environment](./how-to/review-changes.md)
- [Export a project as an Exit Pack](./how-to/exit-pack.md)
- [Validate an Exit Pack without OPSd](./how-to/validate-exit-pack.md)
- [Take over an existing environment](./how-to/take-over-environment.md)

## Concepts

- [What stays in Git and what lives in state](./concepts/project-ownership.md)

## Reference

- [Commands and examples](./reference/commands.md)
- [Manifest fields and lifecycle](./manifest.md)
- [Machine-readable contract](./contract.yaml)
- [Exit Pack contents and metadata](./reference/exit-pack-format.md)
- [Component compatibility](./release/component-contract.md)
- MCP [resources](./reference/mcp-resources.md), [prompts](./reference/mcp-prompts.md),
  [tools](./reference/mcp-tools.md), [server](./reference/mcp-server.md) and
  [MCP Host Configuration](./reference/mcp-hosts.md)

## Contributing

- [Development setup](./contributing/development-setup.md)
- [Release packaging](./release/packaging.md)
- [Release process](./release/process.md)
