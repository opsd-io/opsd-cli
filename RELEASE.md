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

## Failure Recovery

If the release pipeline fails before publication:

1. fix the source commit
2. rerun the pipeline on the same tag only if the tag has not been published
3. otherwise create a new patch release

If a published artifact is wrong:

1. do not silently replace it
2. publish a corrected follow-up release
3. update the changelog and public notes to explain the correction
