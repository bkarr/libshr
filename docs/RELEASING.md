# Releasing libshr

A release is a git tag `v<version>` and a GitHub release with four archives,
each with its SHA-256 sum: for x86_64 and aarch64, and for glibc and musl.
`.github/workflows/release.yml` makes it from the tag; nothing is uploaded by
hand.

## What a release archive holds

`libshr-<version>-<arch>-linux-<gnu|musl>.tar.gz` unpacks to a directory of
the same name:

| | |
|---|---|
| `include/` | the public headers |
| `lib/` | `libshr.a` and `libshr.so` |
| `bin/` | `sharedq`, `sharedmap` and `sharedsl` |
| `README.md`, `CHANGELOG.md`, `LICENSE`, `VERSION`, `docs/DESIGN.md` | |

`sh ci/dist.sh` builds the library and makes the archive for the machine and C
library it runs on, in `dist/`. It then unpacks the archive, builds a program
against each of its libraries and runs it, and runs the utilities. On x86_64
it refuses a library that calls libatomic for `DWCAS`, which on musl would not
be atomic between processes. The entries are in name order and owned by root.

The `gnu` archives are built on Ubuntu 22.04, so they need glibc 2.35 or
later. The aarch64 archives are the generic build. For an older system
(`make rh7`) or a build tuned for a Graviton, build from source.

CI runs `ci/dist.sh` on every push, so a change that breaks the packaging
fails there, not on the day of a release.

## Making a release

1. **Choose the version.** Raise the minor version when a memory layout
   changes, since objects must then be created again and programs rebuilt. A
   version with a suffix, such as `0.21.0-rc.1`, is published as a pre-release.
2. **Set it** in `VERSION`, `README.md` and `CLAUDE.md`.
3. **Write the changelog.** Rename `## Unreleased` in `CHANGELOG.md` to
   `## <version> (<date>)`, for example `## 0.21.0 (2027-01-15)`, and start a
   new `## Unreleased` above it. The section becomes the text of the release.
4. **Check**: `sh ci/release-check.sh v0.21.0`.
5. **Commit and push** to `master`, and wait for CI to pass.
6. **Rehearse** (optional): run the `release` workflow by hand (Actions,
   release, Run workflow) on `master`, with **tag** left empty. It runs CI and
   builds the archives, and publishes nothing.
7. **Tag and push the tag:**

   ```sh
   git tag v0.21.0
   git push origin v0.21.0
   ```

   Or run the workflow by hand on `master` with **tag** `v0.21.0`: it creates
   the tag on the commit it runs on. Do not use the "Draft a new release" page;
   that release would be in the workflow's way.

The workflow then checks the tag, runs all of `ci.yml`, creates a draft release,
builds and attaches the archives, and publishes the release.

If a step fails, nothing is published. Fix the cause, delete the draft release
and the tag (`git push --delete origin v0.21.0`, `git tag -d v0.21.0`) if they
were made, and tag again.

## Using a release

```sh
name=libshr-0.21.0-x86_64-linux-gnu
sha256sum -c $name.tar.gz.sha256
tar -xzf $name.tar.gz
gcc -I$name/include prog.c -L$name/lib -l:libshr.a -lrt -lpthread -latomic
```

The archives are not signed; the sums guard against a damaged download, not a
forged one.
