# What stays in Git and what lives in state

Imagine your team runs a catalog on Kubernetes. You add an orders database to the
manifest. A teammate can now review the change in Git, even though no database
exists yet. The difference comes down to three separate records.

## What does the team want?

The manifest describes the environment. The adjacent `opsd.lock.yaml` records
the module revisions used to generate it. Keeping these files together in Git
lets a reviewer see which change was intentional and which inputs were pinned.
Credentials belong in your team's secret store.

## What will the infrastructure tool read?

OPSd renders files such as `main.tf` from the manifest and its pinned inputs.
In the shop example the database and cluster reference the same private network.
That relationship is visible in the generated code before the team spends money.
Terraform or OpenTofu can read that code independently of OPSd.

## Which resources already exist?

The deployment state maps the resources in the configuration to real objects in
the cloud account. A fresh render in a new directory does not inherit that mapping.
A plan against empty state may propose another cluster, even when the code is
identical. An existing deployment needs its original backend and workspace.

## What changes during a handoff?

An Exit Pack carries the generated project and handoff instructions. The receiving
team still needs separate access to the state, the provider lock file, cloud
credentials and the module sources. Validating the exported files checks the
configuration. It cannot confirm which live cluster the team will manage.

See [how to hand off a project](../how-to/exit-pack.md) or
[review a change to an existing cluster](../how-to/review-changes.md).
