# Build, release, and tap

## Local build

- `./build.sh` runs Swift release build into `~/Library/Developer/Iconkeeper/build`, builds/reuses the icon via `tools/make_icon.sh`, replaces `/Applications/Iconkeeper.app`, embeds `Iconkeeper Helper.app`, copies `IconkeeperTool` and `tools/iconkeeper-helper.sh` into Resources, and codesigns (Apple Development identity when present, ad hoc otherwise).
- Tests: `swift test --scratch-path ~/Library/Developer/Iconkeeper/test-build`. Current suite: 53 tests in 13 suites.
- `CFBundleShortVersionString` is 0.3.0 in Info.plist.in and HelperInfo.plist.in. Update it before cutting a new release tag if needed.

## GitHub release

- Repository: https://github.com/wiggly-sheets/Iconkeeper, default branch `master`.
- Release asset is a zip of `/Applications/Iconkeeper.app`:

  ```bash
  ditto -c -k --keepParent /Applications/Iconkeeper.app /tmp/Iconkeeper-0.3.0.zip
  (cd /tmp && shasum -a 256 Iconkeeper-0.3.0.zip > checksums.txt)
  gh release create v0.3.0 /tmp/Iconkeeper-0.3.0.zip /tmp/checksums.txt --repo wiggly-sheets/Iconkeeper
  ```

- Replacing assets on an existing release uses `gh release upload v0.3.0 ... --clobber`.
- The app is arm64-only in release, signed with an Apple Development certificate, and not notarized.

## Homebrew tap

- Tap repo: https://github.com/wiggly-sheets/homebrew-tap. Casks are generated; never edit `Casks/iconkeeper.rb` by hand.
- Add or change the product in `automation/products.json` (name iconkeeper, repo, kind cask, template, target, one asset `Iconkeeper-{version}.zip` with SHA256_PLACEHOLDER, default sidecar `checksums.txt`).
- Template lives at `automation/templates/iconkeeper.rb` with `VERSION_PLACEHOLDER` and `SHA256_PLACEHOLDER`, `depends_on arch: :arm64`, `depends_on macos: :tahoe`, and caveats about quarantine and helpers.
- From a clean tap checkout: `automation/sync-tap.sh --dry-run --product iconkeeper`, then `automation/sync-tap.sh --apply --product iconkeeper`. The generator resolves the latest release, checks the sidecar digest, renders the cask, lints, commits, and pushes to main.

## Project conventions

- Keep docs and README in normal prose (no caveman compression).
- Do not discard the owner's unrelated working-tree changes. Check `git status` before staging.
- Keep the optional privileged helper optional: the app must still build and apply icons without `/usr/local/lib/iconkeeper`.
