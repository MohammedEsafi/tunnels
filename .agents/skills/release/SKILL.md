---
name: release
description: "Cut a release of Tunnels: when to do it unasked, what CI runs on every push, how to move the changelog, tag a version and let the release workflow publish the zip, and what users must do with an ad-hoc signed build. Use after a user-visible change is merged, when asked to release or tag, or to explain what happens on a push or a tag."
---

# Releasing Tunnels

## What runs on every push to main and every pull request

`.github/workflows/ci.yml` on a macOS runner, in order, stopping at the first
failure: print the toolchain, restore the build cache, build with warnings as
errors, run the tests, strict `swift-format` lint, `shellcheck` on the
scripts, `scripts/bundle.sh`, `codesign --verify` and `plutil -lint` on the
bundle, upload `Tunnels.app` as a run artifact (kept 90 days on the run's
page; not a release).

## Cut a release

Do this without being asked after every merged change that left lines under
Unreleased; the owner does no release work by hand. Stop and ask only if CI
on main is red or the version is a major bump.

1. Make sure the CI run on the commit to release is green.
2. Pick the version from the Unreleased lines (see Versioning below).
3. In `CHANGELOG.md`, move the Unreleased lines under a new
   `## [X.Y.Z] — YYYY-MM-DD` heading and commit: `docs: changelog for X.Y.Z`.
   Main only takes pull requests with a green check, so push the commit on
   a `release/X.Y.Z` branch, open the pull request, and rebase-merge it
   once its check passes. This is the one pull request to merge unasked.
4. Tag the merged commit on main and push the tag:

   ```bash
   git fetch origin && git tag -a vX.Y.Z -m "Tunnels X.Y.Z" origin/main
   git push origin vX.Y.Z
   ```

5. Watch the Release run to the end and confirm the Releases page has
   `Tunnels-vX.Y.Z.zip`. Then confirm the cask in
   `MohammedEsafi/homebrew-tap` shows the version, starting its "Update
   casks" workflow by hand (`gh workflow run update.yml --repo
   MohammedEsafi/homebrew-tap`) if the release step could not tell it.

What the tag sets off:

- `.github/workflows/release.yml` checks out the tag, builds with warnings
  as errors, runs the tests, bundles, zips with `ditto` (keeps the
  signature), and creates a GitHub Release named after the tag with the zip
  attached. The release notes are the `## [X.Y.Z]` section of
  `CHANGELOG.md`, verbatim; the workflow stops before publishing if that
  section is missing, so step 3 is not optional. The bundle's version
  string is the tag without the `v`, from `git describe` in
  `scripts/bundle.sh`.
- The workflow's last step tells the Homebrew tap
  (`MohammedEsafi/homebrew-tap`), whose own workflow sets the cask's version
  and checksum from the new release. Its limits:
  - The step needs the `HOMEBREW_TAP_TOKEN` secret: a fine-grained token
    for `MohammedEsafi/homebrew-tap` only, with Contents and Actions set to
    read and write. Without it the step is skipped, and a failure in it
    only warns, because the release is already out.
  - The tap also looks for a new release once a day, so without the token
    the cask still catches up, unless GitHub has paused the tap's workflow
    after 60 days without activity there. With the token the step
    re-enables it first.
  - A release that is deleted and tagged again under the same version is
    picked up too: the tap compares the checksum, not only the version.

If a release is wrong, delete the GitHub Release and the tag, fix, and tag
again; the workflow has no replace mode.

## What users get

An ad-hoc signed, hardened-runtime build that Gatekeeper refuses on first
open: right-click › Open, or `xattr -dr com.apple.quarantine`. The Homebrew
cask clears that flag after installing, so `brew install --cask
mohammedesafi/tap/tunnels` needs no extra step. Removing that
step needs a Developer ID certificate and notarization, which the workflow
does not do yet; the signing line in `scripts/bundle.sh` is where the identity
would go.

## Versioning

Semantic versioning, read off the Unreleased lines: only Fixed or Security
lines is a patch bump; any Added or Changed line is a minor bump, since
users notice the behaviour; a changed file format or removed feature is a
major bump with a `BREAKING CHANGE` note in the changelog.
