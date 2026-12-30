# Releases can be made on a Mac, the same way as on GitHub

## Why

Every Release run from 22 to 30 December (runs #1–#7) was cancelled with "The job was not acquired by
Runner of type hosted even after multiple attempts": GitHub's `xcode-27` runners did not come, for
15 minutes per job. Nothing in the workflow was wrong. Others report the same
(actions/runner-images#15616). A re-run of #7 on 30 December got a runner for `test` (passed) and none
for `release`.

## What changed

- `scripts/release-local.sh` makes a release on this Mac. It fetches the commit (default `origin/main`;
  it must be on main), builds it in a fresh worktree of its own with that commit's own scripts, runs the
  tests the workflow runs (with a time limit), builds, signs with the Developer ID of team 27S8VA45ZG, notarises, checks,
  asks, publishes the GitHub release and updates the Homebrew tap. `--dry-run` stops before publishing.
  It checks the Swift version (6.4), the certificate and Apple's acceptance of the notary credentials
  before it builds anything, and takes a lock so two releases cannot run at once.
- The steps both share are scripts now, so the workflow and the Mac cannot count or check differently:
  `scripts/release-version.sh` (the version; exit 3 when the commit is already released),
  `scripts/check-release.sh`, `scripts/write-cask.sh`, `scripts/update-tap.sh`. The workflow calls them.
- `scripts/notarize.sh` and `scripts/make-dmg.sh` also take `NOTARY_PROFILE`, credentials kept in the
  keychain with `xcrun notarytool store-credentials`, so no key file has to lie around.

## Verified

- `release-version.sh` on main gives 0.1.1 (0.2.0 with `minor`), refuses an unknown bump, and exits 3 at
  the commit of v0.1.0.
- `check-release.sh 0.1.0` on the published v0.1.0 fails, as it must: that image is ad-hoc signed (it
  was built on 30 November, before releases were signed).
- `write-cask.sh 0.1.0` writes the version and the image's checksum.
- `release-local.sh`: `--help`, an unknown `--bump`, the lock (a second run stops with "already
  locked"), and the pre-checks on this Mac (Swift 6.4 and the Developer ID found; stops because no
  notary profile "splashdown" exists yet).
- The workflow file parses as YAML. `theReleaseIsCheckedForWhatIsAskedOfIt` now checks that the workflow and the
  local script both run `check-release.sh`, and that it holds the signature check. All tests pass.
- After a code review (high), fixed and checked: the script starts from any folder; `--help` shows only
  the help; a relative `NOTARY_KEY` is found from the folder it was called from; a commit older than
  the latest release is refused (an older commit than v0.1.0 refused, main accepted); "release exists"
  tells GitHub's 404 from other errors (v0.1.0 exists, v9.9.9 not found); a GitHub CLI without WRITE
  stops before the build; the tests get a time limit (default 900 s, `SPLASHDOWN_RELEASE_TEST_LIMIT`)
  after which their whole process group is stopped (the group stop tried on a stand-in, not on a hanging
  test); the signing identity comes from the released commit's own script.

## Not verified

- A whole local run: build, signing, notarisation, publishing and the tap. This Mac has no notary
  credentials yet, and a release is the owner's to start.
- `check-release.sh` passing on a correctly signed and notarised build (only its refusal was seen).
- The workflow with the shared scripts on GitHub: no run since the change.
- `update-tap.sh` pushing with the GitHub CLI's credentials.
