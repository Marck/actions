# Shared GitHub Actions

Composite actions used by the workflows in my other repositories. They run as
steps inside the caller's job, so they add no extra job or billed minute.

## scan-image

Scans an image with [Syft](https://github.com/anchore/syft) and
[Grype](https://github.com/anchore/grype), lists every finding in the job
summary and fails on a critical vulnerability that has a fix.

```yaml
- uses: Marck/actions/scan-image@<commit> # v1.0.0
  with:
    image: oci-archive:candidate.tar
    platforms: linux/amd64,linux/arm64
```

| Input | Default | |
| --- | --- | --- |
| `image` | required | A Syft source: `oci-archive:file.tar`, `docker:name:tag`, `registry:host/name@sha256:...` |
| `platforms` | the runner's own | List every platform of a multi-arch image; without it only one is scanned |
| `severity-cutoff` | `critical` | Fail at this severity or higher |
| `only-fixed` | `true` | Fail only when a fix exists; the summary still lists the rest |
| `sbom-artifact` | none | Upload the SPDX SBOMs under this artifact name |

Output `blocked` is `true` when a vulnerability failed the scan, and empty when
the scan itself broke. Both fail the job.

Scan before you publish: build to an archive, scan it, then push that archive.
A private registry image needs a `docker/login-action` step first.

## Using and changing the actions

- No account or API key is needed. Pin a commit; Renovate updates the pin when a
  new version is tagged here.
- Run `tests/verify.sh` (needs podman, or `ENGINE=docker`) before pushing. CI adds
  a scan of a clean and of a vulnerable image; start it by hand under Actions.
- Release: merge, then tag the merge commit `vX.Y.Z`.
