# Release Process

This document captures the internal release runbook for OPSd CLI.

For the public release documentation, see:

- [Release Process](./docs/release/process.md)
- [Release Packaging](./docs/release/packaging.md)

## Release Runbook

Review the version, changelog, and rendered guides in the Release Please PR.
Follow the [release sequence](./docs/release/process.md#release-sequence),
including the website rehearsal and module qualification. Merge the release
PR only after explicit release approval. Release Please creates the version
tag and GitHub Release.

## Preflight

Before tagging, make sure these files are ready:

- `lib/opsd/version.rb`
- `CHANGELOG.md`
- release-facing docs in `README.md`, `SUPPORT.md`, `SECURITY.md`, and `CONTRIBUTING.md`

Verify the suite with:

```bash
sh scripts/ci/run_unit_cli_tests.sh
```

If you changed render paths or release artifacts, also run the relevant smoke
or packaging validation scripts before tagging.

## Archive checks

Use the [candidate qualification commands](./docs/release/process.md#validation)
to check each native archive and the pair before publication. Test the public
installer, shell completion and asdf installation separately after publication.

## Linux compatibility

Build with GNU binutils installed. Packaging reads the version requirements
of the ELF interpreter, native extensions and shared libraries after relocation.
For each Linux asset, publish the measured `glibc_min` from `release.json` in
its release notes and installation and packaging guides. Compare the Current
and tagged pages with the CI summary. The installer reads the corresponding
`runtime/glibc-min` before starting Ruby. Older Linux amd64 bundles 0.3.0
and 0.4.0 require glibc 2.38. Their original tagged installers only probe startup.

Run `sh scripts/ci/check_linux_bundle.sh` on Linux amd64 with Docker to
exercise the legacy installer path on both sides of that boundary.

## Artifacts

The release should publish:

- `opsd_<version>_linux_amd64.tar.gz`
- `opsd_<version>_darwin_arm64.tar.gz`
- a matching `.tar.gz.sha256` file for each archive

If the release is intended for external consumption, make sure the download
URLs and version references in the public docs match the tag.

## After Release

After the tag is published:

- confirm the GitHub Release exists
- confirm the assets download correctly
- confirm `asdf install opsd <version>` works from the release bundle
- confirm the website or release notes reference the same version

If the website needs a public note, mirror the release summary there so the
public support and documentation pages stay aligned with the code release.

Check the automatic website job and the public documentation for the same tag.

## Verify the published release

Before tagging, record the release PR head, website revision and GitLab
`verify:release-rehearsal` URL. Check both builds. Without the provider
catalog only the catalog-dependent example check may skip. The full catalog
build must pass onboarding and Chromium navigation, including versioned
fragments and copyable SSH commands. Repeat if either head changes.

After approval and publication, record the tag commit, automatic Release
Please run, bundle checksums and automatic `build:release-docs` job. Confirm
that the target tag, provider commit and website deployment match those
results. Keep manual interventions in a separate record.

Run this read-only check from the published tag once deployment has finished.
Use the version under review in place of the example.

```sh
gh workflow run opsd-published-release.yml --ref v0.5.1
```

Attach the resulting run URL to the release evidence. Each native runner
checks the public installer against the tag and installs into an empty home.
The installer verifies the downloaded checksum. Compare the version, platform
and provider lock reported by both jobs with the qualified pair. Both jobs
must reach a clean diff and a verified Exit Pack. The website job reads
public HTML for Current, DigitalOcean, the release and the 0.5.0 archive.
It checks visible commands and guide links separately from browser navigation
so CDN rewrites of comments or email addresses do not invalidate the check.
This workflow cannot upload files, start provisioning or republish the site.

## Failure Recovery

1. Before tagging, fix the candidate and repeat qualification. Never move a
   published tag. If a published asset is incorrect, issue a corrected patch
   and explain the correction in the changelog.
2. For interrupted uploads, first rerun failed jobs in the original run
   while its seven-day artifacts remain available. Compare the existing
   archive and checksum bytes with the qualified files. The publishing job
   only adds missing files and stops on a mismatch.
3. If those artifacts have expired, use **Release bundle** with the existing
   release tag (for example `v0.5.1`) and matching checkout
   (`refs/tags/v0.5.1`). A rebuild may produce different bytes. Stop on any
   mismatch and keep the original assets. After successful recovery, the
   workflow syncs the website for the same tag. Check the GitLab
   `build:release-docs` result before retrying publication.
4. For a website failure, inspect the GitLab job, publication commit and
   deployment first. If the correct snapshot is already present, repair
   deployment or wait for the CDN. Only retry **Publish website documentation**
   for that tag if publication is missing and no matching job is running.
   Repeat the read-only verification and record any intervention.
