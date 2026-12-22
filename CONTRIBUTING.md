# Contributing

Thanks for helping improve OPSd CLI.

The shared organization rules are maintained in the
[central OPSd contribution guide](https://github.com/opsd-io/.github/blob/main/CONTRIBUTING.md).

## Before You Start

Start with [Development Setup](./docs/contributing/development-setup.md)
to run this checkout in an empty workspace, find the relevant code and select
local checks. For the installed CLI and support options, see the following guides.

- [Install](./docs/tutorials/install.md)
- [Quickstart](./docs/tutorials/quickstart.md)
- [Support](./SUPPORT.md)

## Local Setup

Use the supported local Ruby version from `.ruby-version`. Run
`ruby scripts/ci/check_setup.rb unit` to check the base test environment.
See [Check your environment](./docs/contributing/development-setup.md#check-your-environment)
for the MCP, platform and packaging checks and their exit codes.

For changes under `lib/`, run `sh scripts/ci/run_rubocop.sh`. See
[Ruby lint](./docs/contributing/development-setup.md#check-ruby-code-with-rubocop)
for prerequisites, the reviewed baseline and the CI examples.

Run the primary test suite with:

```bash
sh scripts/ci/run_unit_cli_tests.sh
```

## CLI unit coverage

For the same suite with coverage, run `ruby scripts/ci/run_cli_coverage.rb`
using the exact MRI version in `.ruby-version`. The MCP protocol workflow
publishes the per-file table in the job summary and keeps the two reports
in `.tmp/cli-coverage/` (`summary.md` and `coverage.json`) as the
`cli-unit-coverage` artifact for seven days.

The denominator includes every executable line and branch alternative
reported by Ruby Coverage for `lib/**/*.rb`. The driver compiles all files
without executing them, so files never loaded by tests contribute zero hits.
A line or alternative counts once if any measured process executed it.
Keep application requires inside the launchers' Ruby code so the `RUBYOPT`
probe runs before application loading. Processes killed before normal shutdown
cannot report their counters. Separate SDK, packaging, real-tool and cloud
runs do not contribute to these numbers.

The README records a release snapshot. When Release Please prepares a
version PR, the version commit also updates the marked coverage block
from the Linux qualification for that same push to `main`. Both badges
link to the measured run attempt. Check its Linux job summary and compare
the two totals, UTC date and source commit with the README. The source link
remains available after the artifact expires. To reproduce the figures,
check out that commit and run the coverage driver with the pinned tools.

The results describe the tested `main` revision used for the candidate.
Ordinary PRs cannot publish coverage. A failed suite, missing report or
mismatched source stops the update. If only a failed job was retried and
the report belongs to a previous attempt, rerun the complete workflow
on current `main`. Keep the `cli-coverage` markers when editing the README.

## Additional checks

The synchronized initialization regression uses local Git archives by default.
To run it against the full public release, set `OPSD_TEST_MODULE_GIT` to a
local checkout of `opsd-io/modules-digitalocean` with the `v0.3.0` tag
and run `ruby -Ilib:test test/synchronized_init_test.rb`. The test verifies
the tagged commit and redirects Git transport to local files.

If you are touching render or smoke behavior, also run the relevant smoke
script for the path you changed.

For MCP changes, also run `sh scripts/ci/run_mcp_protocol_tests.sh` with `uv`
and Python 3.11 available. See [MCP protocol qualification](./docs/reference/mcp-server.md#protocol-qualification)
for the pinned official SDK/schema, local commands, and CI coverage. Packaging,
runtime, or platform workflow changes also require
`sh scripts/ci/run_mcp_real_tools_tests.sh` and a portable bundle build; the build
runs SDK and real-tool qualification against the extracted artifact.

For the published Quickstart, run `ruby scripts/ci/quickstart_smoke.rb`.
It checks the tagged installer, activates the bundle in a temporary Bash home,
checks the public DigitalOcean module pin, and verifies both worker counts.
It needs Bash, Git, curl, tar, a SHA-256 tool, OpenTofu and network access. The workflow
runs on relevant pull requests and can also be started manually. When
refreshing this example, update the documented release, installer checksum, module tag, commit
and expected values together. The check never runs a cloud plan or apply.

## Pull Requests And Commits

Every pull request title and every commit included in it must use:

~~~text
type(scope): short imperative description
~~~

Use a scope from cli, ci, docs, or release, for example
feat(cli): add manifest validation. The ! marker may be used for a breaking
change.

The required Conventional Commits check must pass before merging. Release
Please uses these messages to build the shared release notes, so avoid bare
messages such as feat: ... or fix: ....

## Validation And Releases

Pull requests run public infrastructure checks for Terraform and OpenTofu
through the shared workflows. They generate manifests, render the
configuration, validate it, and run both plans without creating cloud
resources. Changes that affect provider modules or scenarios must update the
corresponding integration coverage.

Real DigitalOcean apply tests run separately through the private workflow.
They are used for a release candidate or changes that affect the lifecycle;
never put cloud credentials in this repository or in a public workflow.

To run **Private infrastructure integration tests** manually, select the
`main` branch in Actions. This creates billable resources. The CLI, DigitalOcean
modules and integration suite each default to `main`. You can also select a
`vX.Y.Z` release tag or a full commit SHA from the respective main history.
The workflow pins all three commits, then uses the release GitHub App to
start `opsd-full-integration.yml` in `opsd-io/private-workflows`. The cloud
token stays there. If the public job stops waiting, check the private run
before starting another one. Cancelling the caller does not cancel the run.

## Good Changes

Prefer changes that are:

- small and focused
- covered by tests
- reflected in docs if they affect user workflow
- compatible with the documented support boundary

## Issues And Pull Requests

Use the repository templates when filing issues or pull requests.

When opening a pull request, include:

- what changed
- why it changed
- how it was tested
- whether docs or release notes need updates

## Reporting Bugs

For bugs, include:

- OPSd version
- command you ran
- expected behavior
- actual behavior
- relevant output or logs

If the bug is security-related, use [Security](./SECURITY.md) instead of a
public issue.

## Documentation changes

Choose a single reader goal for each page in [the documentation index](./docs/index.md).
Tutorials lead to a first result. How-to guides start with the required inputs and
end with a check. Concepts explain decisions. Reference pages describe the contract.

Register public website articles in [website.json](./docs/website.json). Keep the
slug stable when moving a source. The directory sets the documentation group.
Use plain Markdown, one leading title and relative file links. The website renders
the CLI reference separately from the command catalog. Keep the release process,
machine-readable contract and existing public entry points compatible.

Run the unit suite and build the documentation archive with
`sh scripts/release/build_docs_snapshot.sh`. Keep the published CLI example and
provider module pin independent. Update the matching smoke checks when moving
commands between pages. Never execute arbitrary commands copied from Markdown in CI.
