# How the iPhone builds run

**Builds run on Codemagic, from the copy of this repo on the Hetzner server** (git.2-29-174-220.sslip.io).
They do not depend on GitHub. GitHub is only the off-site backup.

- Every push to `main` on the Hetzner copy calls Codemagic (webhook on the Hetzner repo).
- `codemagic.yaml` builds only the app whose files changed: `viba/**` builds the VIBA app; `ios/`, `www/` and config build the Knut app.
- Each build is signed, numbered above the latest App Store Connect build, and uploaded to TestFlight.
- Changes to the websites themselves need no build: the apps load the live sites, so users get them straight away.
- To build by hand: Codemagic → Knut-ios → Start new build → pick "Knut iPhone app" or "VIBA iPhone app".

## Old GitHub workflows (backup only)
This repo is **public**, and GitHub does not bill Actions minutes for public repos, including Mac runners.
So the "Knut iPhone app" workflow (`.github/workflows/ios-app.yml`) is free here. Run it by hand:
Actions → Knut iPhone app → Run workflow → pick the app (`knut` or `viba`).

- Builds can be started manually, and `auto-build.yml` also dispatches a build on pushes to `main` that change app files. Web-only changes do not require a new iOS build.
- If `macos-latest` (Apple silicon) has no free machine and the job fails with "not acquired by Runner",
  run it again with the **runner** input set to `macos-15-intel`.
- Do **not** build iPhone apps from the private `knut` or `viba` repos: Mac minutes there are billed at 10x.
  The iPhone workflow in the `knut` repo is switched off for that reason.

## Xcode Cloud (optional, not set up)
`ios/App/ci_scripts/ci_post_clone.sh` and `viba/ios/App/ci_scripts/ci_post_clone.sh` are ready for Xcode Cloud,
but Apple only lets you create an Xcode Cloud product from Xcode on a Mac, so it has not been connected.
Swappys and Virelle Studios are Expo apps: their GitHub jobs run on Linux and build on Expo's cloud Macs.

## Automatic builds
Codemagic builds automatically on every push to `main` (see the top of this file). The GitHub `auto-build.yml` is a backup only.
