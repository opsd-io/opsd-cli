# Validate an Exit Pack without OPSd

Start with a reviewed `handoff.tar.gz` from the [export guide](./exit-pack.md).
Use a fresh directory. This check can select newer providers, so keep the new
provider lock only for the preview. For a live deployment, follow the
[existing environment procedure](./take-over-environment.md) instead.

To check the demo archive on a machine with tar, Git and OpenTofu 1.11 or
newer, start in the directory containing `handoff.tar.gz`. Adjust the archive
name if you exported a different project.

```bash
handoff="$(mktemp -d)"
tar -xzf handoff.tar.gz -C "$handoff" &&
  cd "$handoff/exit-pack" &&
  tofu init -backend=false -input=false &&
  tofu validate
```

Expect `Success! The configuration is valid.` This checks the configuration only.
It does not connect to your deployment backend or create cloud resources.
