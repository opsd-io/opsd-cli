# OPSd CLI CI coverage checklist

Use [Development Setup](../getting-started/development-setup.md) for the
local commands and prerequisites. This checklist maps changes to the
workflows that exercise them. Check the workflow files for current versions,
path filters and job conditions.

## Pull requests and main

| Workflow | When it runs | What to check |
| --- | --- | --- |
| [MCP protocol](../../.github/workflows/opsd-mcp-protocol.yml) | Every pull request, manual run and reusable call. Release Please calls it on pushes to main. | `protocol` runs the SDK and schema suite on Linux. `qualification` tests real tools and the extracted portable bundle on Linux and macOS. Linux runs the full Ruby suite with coverage and checks glibc. macOS runs the node label test separately. |
| [Candidate Quickstart](../../scripts/ci/qualify_candidate.rb) | Both native bundle jobs in MCP qualification | Compare the built archive, SHA-256, metadata, launcher and instructions with the checkout version. Run profile creation, selection, render and diff in a clean workspace. Export an Exit Pack, then extract fresh copies and run backend-disabled init and validate with Terraform and OpenTofu while OPSd is absent from `PATH`. Check identity, region, provider version and module commit from the archive. The Linux unit suite also checks a pair of archives where only one carries stale instructions. |
| [Public infrastructure plan](../../.github/workflows/opsd-public-plan.yml) | Every pull request, push to main and manual run | The shared workflow uses the compatibility matrix and integration suite. Check the generated render scenarios and both Terraform and OpenTofu plans. It does not apply the stack. |
| [Published CLI Quickstart](../../.github/workflows/opsd-quickstart.yml) | Pull requests matching the listed paths and manual runs | `preview` runs `ruby scripts/ci/quickstart_smoke.rb --platform` against the published bundle. It checks installation, the worker change, the exit pack and platform validation. A change only to Development Setup uses the Ruby regression suite. |
| [Ruby lint](../../.github/workflows/opsd-ruby-lint.yml) | Every pull request and push to main | Run [RuboCop](../getting-started/development-setup.md#check-ruby-code-with-rubocop) against the reviewed baseline and verify the clean and failing examples. |
| [Workflow lint](../../.github/workflows/opsd-workflow-lint.yml) and [Conventional Commits](../../.github/workflows/opsd-conventional-commits.yml) | Both on pull requests, workflow lint also on main | Check Actions definitions, PR titles and every commit title. |

For a push to `main`, open the **Release Please** run for the commit.
Under `mcp-qualification`, expect one SDK/schema job and one complete workflow
and bundle job each for Linux and macOS. A separate **MCP protocol** run
for that same push would duplicate the checks. The release job requires
all three to succeed. A failure or cancellation blocks it.

The Linux coverage step runs [the coverage driver](../../scripts/ci/run_cli_coverage.rb),
which calls [the Ruby suite](../../scripts/ci/run_unit_cli_tests.sh) for
`test/*_test.rb`. The job summary and seven-day `cli-unit-coverage` artifact
report line and branch coverage under `lib/`. See [Contributing](../../CONTRIBUTING.md#cli-unit-coverage)
for the denominator and subprocess handling. SDK, packaging and cloud runs
are outside those numbers.

When Release Please updates a version PR, check the README badges in
the version commit against the Linux summary for the linked `main` run.
Both percentages, the UTC date and the measured SHA should agree. Only
merging the release PR changes the badges on the default branch.

## Regression checks by change

- **Profiles and discovery** — exercise the empty workspace in
  `test/synchronized_init_test.rb`. Check selection, overrides and legacy
  token handling in `test/cli_profiles_test.rb`, and pinned metadata in
  `test/pinned_provider_catalog_test.rb`.
- **Manifest and rendering** — check invalid inputs, preservation of existing
  files and complete publication with `test/manifest_types_test.rb`,
  `test/manifest_operations_test.rb` and `test/render_output_test.rb`.
  Check the supported foundation in `test/digitalocean_kubernetes_foundation_test.rb`.
- **Day-two changes and handoff** — cover supported mutations and rejected
  edits in `test/doks_mutations_test.rb`. Check drift and portability with
  `test/managed_output_test.rb` and `test/exit_pack_exporter_test.rb`.
- **Command contracts** — check help, completion, CLI error handling and
  the corresponding MCP tests. Include `test/cli_verify_plan_test.rb` when
  changing plan decisions or exit status.

## Release and manual workflows

- [Release integration](../../.github/workflows/opsd-release-integration.yml)
  checks release candidates. [Qualification exemption](../../.github/workflows/opsd-release-qualification-exemption.yml)
  reports the exemption for ordinary PRs after Conventional Commits.
- [Release Please](../../.github/workflows/opsd-release-please.yml) calls
  MCP qualification on main before the release job. [Release bundle](../../.github/workflows/opsd-release-bundle.yml)
  handles release tags and manual builds. [Website docs](../../.github/workflows/opsd-website-docs.yml)
  triggers documentation publication.
- [Manual private integration](../../.github/workflows/opsd-private-integration.yml)
  can create billable resources. Local setup and public plan checks need no
  private dispatch or cloud credentials.

Update the affected tests, guide and workflow together when changing a
supported scenario or its prerequisites.

## Updating the shared release workflows

Both release entry points pin the same full commit from
[public-workflows](https://github.com/opsd-io/public-workflows). To update it,
review the changes to `release-please.yml`, its local nested bundle call and
`cli-release-bundle.yml`. Update both `uses` references and the 12-character
prefix in each job name together. Confirm the tag supplied to the website is
the tag that passed both native checks and the combined archive check.
Check both tag pushes and manual recovery. The website job requires a
successful bundle job, and unchanged generated files should produce no commit.

Run these checks from the CLI repository with a clean sibling checkout of
the reviewed revision. They read workflow declarations, simulate uploads
and update a temporary local release branch without publishing a release.

```bash
actionlint
OPSD_PUBLIC_WORKFLOWS_CHECKOUT=../public-workflows ruby test/release_workflow_test.rb
ruby test/release_coverage_test.rb
(
  cd ../public-workflows
  actionlint
  bash tests/release-coverage.sh
  bash tests/release-bundles.sh
)
```

The CLI check uses `git show` at the pinned commit, so fetch that revision
into the sibling checkout first. Check the coverage artifact handoff, the
release tag output and the website inputs and secrets whenever the contract
changes. After a run, match the job name prefix and the full revision in the
run's reusable workflow references against the reviewed commit.

```bash
gh api "repos/opsd-io/opsd-cli/actions/runs/$RUN_ID" \
  --jq '.referenced_workflows[] | [.path, .sha] | @tsv'
```
