# Release Process

This page describes the public release flow for OPSd CLI.

The cross-component contract for the CLI, asdf plugin, and provider modules is
documented in [component-contract.md](component-contract.md).

## Release Overview

OPSd CLI releases are versioned with git tags in the form `vX.Y.Z`.

Each release should publish:

- Linux amd64 and macOS arm64 archives with a SHA-256 file for each
- an `asdf` install path
- website documentation for the same tag

## What Gets Updated

Before tagging a release, update:

- `lib/opsd/version.rb`
- `CHANGELOG.md`
- release-facing wording in `README.md`, `SUPPORT.md`, `SECURITY.md`, and `CONTRIBUTING.md`

## Release Sequence

Use this sequence for a normal versioned release:

1. Confirm the release scope and target version.
2. Check the version in the Release Please PR against `lib/opsd/version.rb`.
3. Review the matching release heading and changes in `CHANGELOG.md`.
4. Run the unit suite and require the [website rehearsal](#website-release-checks) and module qualification.
5. After release approval, merge the release PR. Release Please creates the `vX.Y.Z` tag and GitHub Release.
6. CI [qualifies the native bundles and the pair](#validation) before uploading any release assets.
7. Verify the website publication job for the exact tag after the bundles are available.
8. Download the public assets, verify checksums and test installation with asdf.
9. [Review the published developer journey](#review-the-published-developer-journey).
10. Mirror any important release note on the website if public-facing messaging needs to stay aligned.

## Website release checks

The required `release-integration / qualified` check sends the release PR
head SHA to the website's `main` pipeline before dispatching cloud tests.
The `verify:release-rehearsal` job checks that SHA against the release
branch, builds historical guides and the candidate in a temporary directory,
then tests onboarding with and without the pinned DigitalOcean catalog.
It simulates candidate downloads and cannot publish documentation.

The GitHub summary records the CLI revision, website revision, pipeline ID
and successful job ID. A missing, skipped or failed job, an unreadable
pipeline or a timeout blocks qualification. Check the GitLab job log.
For version mismatches, review the DOKS guide's supported release range,
the installation commands, Setup and Quickstart links. Fix candidate
sources before tagging. Re-run qualification after either revision changes.

After bundle publication, including manual recovery, GitHub waits for
`build:release-docs` on a GitLab pipeline for the same release tag.
If this fails, inspect the existing job and the
website's publication commit before retrying **Publish website documentation**
on `main` with the original tag. Check the deployed URLs separately.
A website failure does not roll back an existing CLI release.

## macOS runner queue delays

Read the job timestamps separately: the time between a workflow being
requested and a runner starting is queue time; the job's start-to-finish time
is execution time. A job that has not started has not run its tests. Keep the
macOS ARM64 qualification enabled because it produces and tests the native
release bundle.

If the macOS job is queued, wait and inspect its status before taking action.
At 15 minutes without a runner, check GitHub Actions service status and the
run's runner assignment details. If the job is still queued and no runner has
started it, allow the current attempt to finish or cancel it deliberately
before retrying. Do not start a parallel duplicate qualification run. If a
job has started and then fails, inspect its step logs and uploaded diagnostics
before deciding whether a retry is useful.

Before retrying a release or website publication, inspect the existing run,
tag, release assets and website publication commit. Retry only the failed
stage when its previous attempt did not publish; use the original release tag.
Do not dispatch the complete release workflow again just to recover a queued
or failed website step. The workflow's publication job is not idempotent by
assumption, so verify the result before repeating it.

Recent observations show the delay is variable. On 1 January 2027, two
successful macOS bundle qualification jobs started 5m 06s after their runs
were created and 11s after their runs were created; execution took 1m 31s and
1m 47s. The incident recorded above waited 15m 02s before cancellation, then
10m 05s for a retry, while execution took 1m 38s. This points to intermittent
GitHub-hosted runner capacity rather than slow test execution, but the sample
is too small to establish a persistent cause or trend.

Keep the macOS ARM64 job and current release approval gates. Splitting the
qualification into another macOS job would add another runner request, while
changing to an Intel runner would stop qualifying the published ARM64 bundle.
There is no evidence yet that either change would reduce total delay. Revisit
concurrency only if timestamp data shows independent jobs are waiting behind
this workflow, and preserve the existing no-duplicate-run guard.

Configure the numeric project variable `OPSD_WEBSITE_GITLAB_PROJECT_ID`,
the pipeline trigger secret `OPSD_WEBSITE_GITLAB_TRIGGER_TOKEN` and a
separate `OPSD_WEBSITE_GITLAB_READ_TOKEN` secret with project-scoped
`read_api` access to pipelines and jobs. Enable the website trigger rules
and provision both secrets before enabling these checks. To exercise the
workflow locally with mock responses, install jq and run
`ruby -Ilib:test test/website_pipeline_test.rb`.

## Release qualification check

Release candidate PRs must pass both `release-integration / qualified` and
the GitHub App check `OPSd release qualification`. The App check is tied to
the exact candidate SHA and the individual dispatch attempt. The private
workflow verifies the selected CLI, module and integration-test revisions
before it publishes a result. A completed check is terminal; a later or stale
run cannot replace it.

Ordinary PRs do not run the DOKS release qualification. After the ordinary PR
conventional-commit check passes, the exemption workflow confirms that the
SHA still belongs to an open non-release PR and reports success for the App
check. The release PR check retains its separate qualification path.

The asynchronous mode lets the release PR workflow finish after dispatch;
the required App check stays in progress until the private workflow reports
success, failure or cancellation. If a candidate needs another attempt,
rerun qualification from the release PR so it receives a fresh request and
check ID. Do not retry the private workflow directly, since its completion
callback is scoped to the original attempt.

If the asynchronous result path is unavailable, set
`OPSD_RELEASE_QUALIFICATION_MODE` to `shadow`. The public job will wait for
the same private result while continuing to publish the App check. Keep both
required check contexts in the active `Protect main` ruleset during fallback
and recovery; do not remove either check to unblock a candidate. An App check
that remains pending or has a non-success conclusion blocks the release PR.

## Recover a stale release PR

The release maintainer checks the current PR head before approving any cloud
run. Release Please runs on pushes to `main` after MCP qualification. A
successful run can leave the PR unchanged when the release notes and version
are unchanged. Inspect the Release Please job and compare commits directly.

```bash
pr=267
repo=opsd-io/opsd-cli
head=$(gh pr view "$pr" -R "$repo" --json headRefOid --jq .headRefOid)
gh api "repos/$repo/compare/main...$head" --jq '{base: .base_commit.sha, behind: .behind_by}'
gh run list -R "$repo" --commit "$head" --event pull_request --json name,headSha,status,conclusion,url
gh pr checks "$pr" -R "$repo" --required
```

Use the active release PR number. If it is behind, finish the planned fixes
on `main` and let Release Please refresh the PR. If it still omits commits,
use GitHub's **Update branch** on the release PR after reviewing the diff.
Resolve conflicts through the release maintainer. Check that the version
and changelog still match the release, then repeat the comparison on the new
head. Reopening an old head only repeats qualification of that old commit.

If another change reached `main` while the release PR was being written,
the coverage guard may have stopped the source version update. An unchanged
PR can then cause Release Please to skip both the coverage download and
the version update. Check those steps and the README coverage source before
approving cloud tests. On the candidate checkout, run the same preflight as
the release integration workflow with the actual PR title.

```bash
export RELEASE_TITLE="$(gh pr view "$pr" -R "$repo" --json title --jq .title)"
ruby -r./scripts/ci/qualify_candidate -e 'CandidateQualification.check_release_pr!(ENV.fetch("RELEASE_TITLE"))'
```

For `action_required` with zero jobs, inspect the merge box on the PR
and open the matching Actions run. [GitHub requires approval](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow)
for pull request workflows triggered by a bot creating or updating the PR
with `GITHUB_TOKEN`. A maintainer with write access reviews the actor, code,
workflow and target SHA before selecting **Approve workflows to run** for
the refreshed candidate. If no approval is available, check the Actions
policy and run notice with the repository administrator. Never substitute
an exemption, skipped job or successful `main` run for release evidence.

Before tagging, link the exact PR head, main comparison, required checks and
the website's `verify:release-rehearsal` job for that head. Check the
`release-pair` artifact against the integration run summary. Record the test
commit, compatibility file, engine versions, first failing phase, normal
destroy, recovery destroy and inventory audit for each engine. A smoke run
with only OpenTofu cannot resolve a failed Terraform lifecycle. If an audit
is missing, verify the run-owned inventory before authorizing a repeat.
Keep the PR open until a separate release decision.

## Qualify the CLI and DigitalOcean modules together

The release and ordinary PR checks use the same GitHub App. Set the
repository variable `OPSD_RELEASE_APP_CLIENT_ID` to the app's client ID
and keep its private key in the `OPSD_RELEASE_APP_PRIVATE_KEY` secret.
The numeric App ID and the client ID are different identifiers.

Publish the intended stable DigitalOcean modules release before qualifying
the CLI release PR. After the usual workflow approval, the release check
resolves the latest published stable GitHub release tag to a commit. It
runs the candidate CLI at the PR head in an empty workspace, without a
module override or cloud credentials. The initialized manifest, workspace
lock and rendered lock must agree with the published repository, tag and
commit before private integration can start.

Review the CLI SHA, integration test SHA, module tag and module SHA, installed OpenTofu version
and managed policy version in the run summary. The candidate lifecycle
contract must list all three component versions as supported. A deprecated
component can produce a warning during local review but blocks a new release.
If a new module tag or tool version is unlisted, verify it with the DOKS
workflow and review the exact entry in `docs/contract.yaml` before retrying.
Keep the OpenTofu pin aligned with `.tool-versions`. The
`release-pair` artifact records those inputs on the first execution.
GitHub can label the first approved execution as attempt 2. It creates the
artifact only if attempt 1 reported `action_required` for the same PR head
and ran zero jobs. If the attempt history cannot be read, qualification stops.

A full retry after execution must recover the original artifact and verify
that the pair and test revision still match. Retrying only a failed dispatch reuses
the successful verification job's outputs. If the artifact is missing or
the pair has changed, start a new qualification by reopening the release PR
or updating its head and approve the new run. Never substitute a branch
for a missing release. Requalify after publishing newer modules.

## Review the published developer journey

Before tagging, check the candidate with the release qualification above.
Run the following checks on guide changes and again after publishing the
bundle and rebuilding the website. The smoke test checks the commands in
the checkout and in the published bundle. It downloads
the tagged installer, checks its SHA-256 digest and checks `opsd version`
before using that binary. Keep any older compatibility job separate.
An unpublished candidate needs its own qualification.
The reviewed provider for the Quickstart is DigitalOcean v0.3.0 at commit
`43831065adb68e6a4464da1d7686e5fb89c974ae`. Check this pin separately from the CLI tag.

The published 0.5.0 archives contain guides written for 0.4.1. The smoke
test checks those archived version labels and their installer example as
shipped. It executes only the verified 0.5.0 installer and requires 0.5.0
in the binary and generated locks. Both sets of guides must match the same
preview, scaling and export commands. Remove the archive exception when
advancing the smoke test to a release with matching guides.

### Check the commands

From the CLI checkout, use Ruby 3.4.10, Bash, curl, Git, tar and the tool
versions in [Published CLI Quickstart](https://github.com/opsd-io/opsd-cli/blob/main/.github/workflows/opsd-quickstart.yml).
Public downloads require network access. No cloud credentials are needed.
On macOS, if Terraform cannot start the provider with a long temporary
path, run the smoke test with `TMPDIR=/tmp` to shorten its socket path.

```bash
sh scripts/ci/run_unit_cli_tests.sh
ruby scripts/ci/quickstart_smoke.rb --platform
```

1. Check the printed CLI version, module tag and commit against the release
   under review. When moving the examples forward, review the installer
   checksum, both module pins, expected file changes and validation counts
   together. Keep the runtime smoke pinned until the replacement is downloadable.
2. Check that the README, Setup and Quickstart produce the same starter.
   Compare `main.tf`, `variables.tf`, `outputs.tf` and `opsd.auto.tfvars`.
   The scale command should change both `replicas` and `config.node_count`
   from one to two in the copied manifest. Only `node_count` should change
   in the rendered variables file. Check the original manifest stays intact.
   Adding PostgreSQL or Valkey should change only `main.tf`. Removing it
   should restore all four files. The Exit Pack should preserve the two-worker
   configuration and replace module tags with commit hashes in `main.tf`.
   Validate the extracted project without OPSd. The plan checks use synthetic
   creation and deletion records. Never supply a customer plan.
3. Check the [published validation counts](https://opsd.io/docs/releases/0.5.0/setup#check-offline-validation-coverage).
   Require the same results online and offline. Basic GitOps should report
   68 valid and 3 skipped. HTTPS should report 116 valid and 9 skipped.
   Independently verify that only CRD definitions were skipped. Require
   the bundled Gateway schema and a supported lifecycle snapshot.
   Check `opsd diff` before initialization (0), after initialization (1)
   and for a missing directory (2). Inspect any unmanaged entries against
   the symlinks in the pinned DigitalOcean modules.
4. Build the website with the matching DigitalOcean tag. Run
   `node --test scripts/onboarding.test.mjs` with `OPSD_MODULES_ROOT` set
   to the parent of the provider checkout. Check for zero skips. Compare
   Current, the versioned pages, the DOKS catalog and the demo. After deployment,
   copy both GitHub SSH examples from the rendered guide and check the URL.

Keep live evidence separate. Record the scope and URL for the release pair
under review. The [foundation run](https://github.com/opsd-io/opsd-cli/actions/runs/49341461068)
covers infrastructure only. Track [platform qualification](https://github.com/opsd-io/opsd-cli/issues/212)
and [monitoring persistence](https://github.com/opsd-io/integration-tests/blob/0fea43a4d359693e0608db3c2e721cda5637ec52/README.md#monitoring-persistence)
separately. This review never provisions resources, publishes files or changes a cluster.

### Observe a first-time developer

Give a developer unfamiliar with OPSd a clean shell, the homepage and only
the prompt below. Start timing when the homepage opens. Let them choose
their route. Stop before any credential entry, publishing or cloud changes.

> Would this fit a team starting a new Kubernetes environment? What if
> they already have a cluster? Show what you can generate locally, compare
> one worker with two and demonstrate how another operator can continue
> without OPSd. Explain when charges could start and who keeps the state
> and credentials. Use only public downloads and local files.

Record when the reader first opens a generated file and can explain what
it tells them. Note the file and their explanation. If they need a hint,
record the page, elapsed time and wording before continuing. Mark each task
as completed independently, completed with help or incomplete.

After the session, check their answers against the
[DOKS evaluation](https://opsd.io/docs/releases/0.5.0/doks-evaluation)
for this release. Listen for the distinction between local configuration
and a running cluster. The first `tofu apply` can create billable resources.
The team keeps the state and credentials. For an existing environment,
the Exit Pack alone cannot replace the original backend and state.

| Record | Capture |
| --- | --- |
| Context | Date, human or simulation, OS, shell, starting URL, CLI, module commits and OpenTofu version |
| Observed | Time to first useful file, exact worker delta, archive contents, validation result and any help |
| Reader's explanation | Supported provider and Git host, existing cluster limits, first billable action, state ownership and exit route |
| Reviewer interpretation | Suspected causes, proposed edits and steps to repeat, kept separate from observations |
| Evidence | Smoke and site run links, skipped kinds, failing page, step, expected and actual output, separate live run |

**Rehearsal, 15 December 2026.** An AI reader used a local site build on
macOS arm64 with Bash, CLI 0.3.0, DigitalOcean v0.3.0 (`43831065`) and
OpenTofu 1.12.6. It inspected the variables and lock at 25 seconds, saw
only `node_count` change from 1 to 2 at 37 seconds and validated the
extracted project without OPSd at 46 seconds. No hints were given. The
workspace was recreated with an explicit temporary path for isolation.
The reader identified the new DOKS and GitHub path, stopped before
`tofu apply` and assigned state and credential custody to the team.

This rehearsal checks the exercise. A human reading session is still pending.
Do not use the rehearsal times as a developer benchmark. Record the
0.4.0 human exercise separately in [#308](https://github.com/opsd-io/opsd-cli/issues/308).
A passing automated run provides no evidence of unaided comprehension.

## Validation

Run `scripts/ci/qualify_candidate.rb` from the exact candidate checkout with
Ruby from `.ruby-version`. Set `RELEASE_TAG` to the reviewed `vX.Y.Z` tag.
Each native CI job places its archive and corresponding `.tar.gz.sha256`
file in `dist/`. For a local build, follow the
[packaging instructions](./packaging.md) and generate a checksum immediately
after building. Set `PLATFORM` to `linux_amd64` or `darwin_arm64`.

```bash
archive="opsd_${RELEASE_TAG#v}_${PLATFORM}.tar.gz"
(cd dist && shasum -a 256 "$archive" > "$archive.sha256")
```

Keep the original checksum when checking a downloaded artifact. Run the
same qualification command on each platform.

```bash
ruby scripts/ci/qualify_candidate.rb "$RELEASE_TAG" "$PLATFORM" dist
```

The check compares the exact tag with the source version, the changelog
heading (including Release Please links), the archive name, `release.json`,
the extracted launcher and the installation examples. It verifies the
checksum and runs the Quickstart through diff and Exit Pack in a temporary
workspace. The module tag and commit are checked separately from the CLI
version. No cloud credentials are required.

After both native checks pass on the same revision, collect the two archives
and their checksum files in one `dist/` directory. The publishing job repeats
the file and documentation checks without executing foreign binaries.

```bash
ruby scripts/ci/qualify_candidate.rb "$RELEASE_TAG" all dist
```

Missing or inconsistent artifacts block upload. The
[published developer journey](#review-the-published-developer-journey)
continues to use a downloadable release while the candidate is being built.

## After Release

After the tag is published:

- confirm the GitHub Release exists and links to the release assets
- confirm the assets download correctly
- confirm `asdf install opsd <version>` works from the release bundle
- confirm the website or release notes reference the same version

Review the automatic website publication for the same tag.

## macOS runner contract

GitHub-hosted runners use `ruby/setup-ruby` with `.ruby-version`. The shared
workflow selects rbenv on self-hosted runners and exports `OPSD_RUBY_BIN`.
The bundle build rejects the macOS system Ruby.
