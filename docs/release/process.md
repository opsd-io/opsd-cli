# Release Process

This page describes the public release flow for OPSd CLI.

The cross-component contract for the CLI, asdf plugin, and provider modules is
documented in [component-contract.md](component-contract.md).

## Release Overview

OPSd CLI releases are versioned with git tags in the form `vX.Y.Z`.

Each release should publish:

- a portable CLI bundle
- an `asdf` install path
- a docs snapshot for the same tag

## What Gets Updated

Before tagging a release, update:

- `lib/opsd/version.rb`
- `CHANGELOG.md`
- release-facing wording in `README.md`, `SUPPORT.md`, `SECURITY.md`, and `CONTRIBUTING.md`

## Release Sequence

Use this sequence for a normal versioned release:

1. Confirm the release scope and target version.
2. Update `lib/opsd/version.rb` to the new version.
3. Update `CHANGELOG.md` with a short summary of what changed.
4. Run the unit test suite and qualify the candidate with the published modules.
5. Create the git tag `vX.Y.Z` on the release commit.
6. Let CI build and publish the release artifacts to the GitHub Release.
7. Let the website trigger consume the exact CLI tag after bundle publication.
8. Let the post-release verification download the public assets, verify checksums, and run the asdf install smoke.
9. [Review the published developer journey](#review-the-published-developer-journey).
10. Mirror any important release note on the website if public-facing messaging needs to stay aligned.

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

Review the CLI SHA, module tag and module SHA, installed OpenTofu version
and managed policy version in the run summary. The candidate lifecycle
contract must list all three component versions as supported. A deprecated
component can produce a warning during local review but blocks a new release.
If a new module tag or tool version is unlisted, verify it with the DOKS
workflow and review the exact entry in `docs/contract.yaml` before retrying.
Keep the OpenTofu pin aligned with `.tool-versions`. The
`release-pair` artifact records those inputs. A retry of the full workflow
checks that the pair still matches. Retrying only a failed dispatch reuses
the successful verification job's outputs. If the artifact is missing or
the pair has changed, start a new qualification by reopening the release PR
or updating its head and approve the new run. Never substitute a branch
for a missing release. Requalify after publishing newer modules.

## Review the published developer journey

Before tagging, check the candidate with the release qualification above.
Run the following checks on guide changes and again after publishing the
bundle and rebuilding the website. The smoke test downloads the release
named in the examples. It cannot certify an unpublished candidate.

### Check the commands

From the CLI checkout, use Ruby 3.4.10, Bash, curl, Git, tar and the tool
versions in [Published CLI Quickstart](https://github.com/opsd-io/opsd-cli/blob/main/.github/workflows/opsd-quickstart.yml).
Public downloads require network access. No cloud credentials are needed.

```bash
sh scripts/ci/run_unit_cli_tests.sh
ruby scripts/ci/quickstart_smoke.rb --platform
```

1. Check the printed CLI version, module tag and commit against the release
   under review. When moving the examples forward, review the installer
   checksum, both module pins, expected file changes and validation counts
   together. Keep the existing examples until their replacement is downloadable.
2. Check that the README, Setup and Quickstart produce the same starter.
   Compare `main.tf`, `variables.tf`, `outputs.tf` and `opsd.auto.tfvars`.
   The worker change should affect only `node_count` in the variables file.
   Adding PostgreSQL or Valkey should change only `main.tf`. Removing it
   should restore all four files. The Exit Pack should preserve the two-worker
   configuration and replace module tags with commit hashes in `main.tf`.
   Validate the extracted project without OPSd. The plan checks use synthetic
   creation and deletion records. Never supply a customer plan.
3. Check the [expected counts for the workspace filesystem](../getting-started/setup.md#check-offline-validation-coverage).
   The smoke test checks the published CLI result and independently revalidates
   the rendered files with lowercase chart schema names outside the CLI cache.
   On CLI 0.3.0, offline Gateway
   validation lacks a schema and the [lifecycle example](https://github.com/opsd-io/opsd-cli/blob/main/docs/reference/commands.md#verify-policy-and-compatibility)
   reports missing upgrade paths. The test reproduces those exact failures.
   A passing run does not qualify either operation for deployment.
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
[DOKS evaluation](https://opsd.io/docs/releases/0.3.0/doks-evaluation)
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
Do not use the rehearsal times as a developer benchmark.

## Validation

Release validation should confirm:

- `bin/opsd version`
- portable bundle build
- checksum generation
- `asdf` install smoke
- shell completion smoke

The CI pipeline already covers these checks in the release jobs, so the main
goal before tagging is to make sure the release commit is ready for those jobs
to run cleanly.

## After Release

After the tag is published:

- confirm the GitHub Release exists and links to the release assets
- confirm the assets download correctly
- confirm the package registry URLs remain available independently of CI job artifacts
- confirm the post-release verification job is successful
- confirm `asdf install opsd <version>` works from the release bundle
- confirm the website or release notes reference the same version

The website can also consume the tagged docs snapshot asset directly so the
published docs match the release tag rather than the default branch.

## macOS runner contract

The macOS bundle job requires the protected CI variable
`OPSD_MACOS_RUBY_BIN`. It must point to a runner-managed Ruby `3.4.10` binary;
the job verifies the exact version and rejects the macOS system Ruby. The
runner image or provisioning procedure must keep this path stable and be
documented alongside the runner configuration.
