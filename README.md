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
| `image` | required | A Syft source: `oci-archive:file.tar` (no layer over 2 GiB), `oci-dir:folder`, `docker:name:tag`, `registry:host/name@sha256:...` |
| `platforms` | the runner's own | List every platform of a multi-arch image; without it only one is scanned |
| `severity-cutoff` | `critical` | Fail at this severity or higher |
| `only-fixed` | `true` | Fail only when a fix exists; the summary still lists the rest |
| `sbom-artifact` | none | Upload the SPDX SBOMs under this artifact name |

Output `reports` is a folder with every finding as JSON. Output `blocked` is `true` when a vulnerability failed the scan, and empty when
the scan itself broke. Both fail the job.

Scan before you publish: build to an archive, scan it, then push that archive.
A private registry image needs a `docker/login-action` step first.

## build-image

Builds to a local OCI layout, scans it with `scan-image`, and only then pushes that
exact image. Replaces the QEMU, Buildx, login, metadata, build and scan steps.

```yaml
permissions:
  contents: read
  packages: write
steps:
  - uses: actions/checkout@<commit>
  - uses: Marck/actions/build-image@<commit> # v1.1.0
    with:
      image: ghcr.io/owner/app
      platforms: linux/amd64,linux/arm64
      tags: |
        type=raw,value=1.2.3
        type=raw,value=latest,enable={{is_default_branch}}
      push: ${{ github.ref == 'refs/heads/main' }}
```

`tags` takes [metadata-action rules](https://github.com/docker/metadata-action#tags-input).
With `push` off it still builds and scans. Outputs: `digest` and `tags`. All
inputs, such as `file`, `build-args`, `no-cache` and `sbom-artifact`, are described in
[action.yml](build-image/action.yml).

## merge-image

For native builds with one job per platform: give `build-image` a single platform
and `digest-only: "true"`, then combine them in a job that `needs` those builds.

```yaml
- uses: Marck/actions/merge-image@<commit> # v1.1.0
  with:
    image: ghcr.io/owner/app
    tags: type=raw,value=1.2.3
```

## check-image

For a weekly check of an image that is already published. It acts on `high` and
`critical` vulnerabilities that have a fix:

- System packages (deb, apk, rpm): it starts `rebuild-workflow`, if given.
- Everything else, and system packages when the last rebuild failed or did not
  bring a fix that is over two weeks old: it opens an issue, updates it every week, and closes it once solved. In a repository without
  issues the job fails instead, so GitHub sends a mail.

```yaml
on:
  schedule:
    - cron: "17 5 * * 6"
  workflow_dispatch:
jobs:
  check:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      packages: read
      issues: write
      actions: write # only to start the rebuild
    steps:
      - uses: Marck/actions/check-image@<commit> # v1.3.0
        with:
          image: ghcr.io/owner/app:latest
          rebuild-workflow: build.yml
```

The rebuild workflow needs a `workflow_dispatch` input `no-cache`, passed on to
`build-image`. Without it the cached layers keep the old packages. The rebuild runs
on the default branch, so do not use it when that holds unreleased changes.

## keepalive

GitHub disables a schedule after 60 days without a commit. This pushes an empty
commit once the last one is 45 days old. The job needs `contents: write`.

```yaml
- uses: Marck/actions/keepalive@<commit> # v1.1.0
```

## setup-xcodegen

Installs a pinned [XcodeGen](https://github.com/yonaskolb/XcodeGen) on a macOS
runner. Faster than `brew install`, and every build gets the same version.

```yaml
- uses: Marck/actions/setup-xcodegen@<commit> # v1.2.0
```

## Using and changing the actions

- No account or API key is needed. Pin a commit; Renovate updates the pin when a
  new version is tagged here.
- Run `tests/verify.sh` (needs podman, or `ENGINE=docker`) before pushing. CI also
  runs every action for real, against a registry on the runner; start it by hand
  under Actions.
- Release: merge, then tag the merge commit `vX.Y.Z`.
