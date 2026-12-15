# Releasing Chocolate

A public release is a Developer ID signed, notarized and stapled `Chocolate.zip` on GitHub Releases, plus an
`appcast.xml` next to it that installed copies check for updates (Sparkle). `install.sh` stays the way to build a
copy for this Mac only: those builds have no update key, so they never check for updates.

## One-time setup on the releasing Mac

| What | Where it lives |
|---|---|
| Certificate "Developer ID Application: Chelone Labs, LLC (S6L7V2TJK3)" | login keychain |
| notarytool profile `chelonelabs-notary` (App Store Connect API team key) | login keychain |
| Sparkle EdDSA private key, shared by all Chelone Labs tools | login keychain, account `chelonelabs` (`generate_keys --account chelonelabs`) |
| Sparkle public key | `Support/sparkle-public-key.txt` (committed; safe to publish) |

Sparkle's tools (`generate_keys`, `sign_update`) come with the Swift package, under
`~/Library/Developer/Xcode/DerivedData/Chocolate-*/SourcePackages/artifacts/sparkle/Sparkle/bin/`.
**Never lose the Sparkle private key:** without it, installed copies can't verify any future update.

## Each release

1. Commit everything. Pick the version (`1.0.0`, then `1.0.1` for fixes, `1.1.0` for features).
2. `./release.sh 1.0.0`. It archives, exports for Developer ID, notarizes (a few minutes), staples, signs the zip
   for Sparkle, writes the appcast and creates a **draft** release `v1.0.0` with both files.
3. Download `Chocolate.zip` from the draft and open it on a Mac account that has never run Chocolate.
4. Publish: `gh release edit v1.0.0 -R arizakevin/chocolate --draft=false`. From then on, `releases/latest`
   points at it: the website's download link and every installed copy's update check.

5. Homebrew: copy `build/chocolate.rb` (written by `release.sh`) to `Casks/chocolate.rb` in the public tap repo
   `arizakevin/homebrew-tap`, commit and push, then delete `build/chocolate.rb`. The first time, create the tap:
   `gh repo create arizakevin/homebrew-tap --public` with a `Casks/` folder and a short README. ScrollFlip and
   Timeglade casks go in the same tap. Check it with `brew install --cask arizakevin/tap/chocolate` on a clean Mac
   account. Sparkle updates the app itself (`auto_updates true`), so brew doesn't fight it.

`./release.sh 1.0.0 --local` does steps 2's build and notarization without uploading, for a dry run. Delete
`build/release` afterwards.

## Things a release must not break

- **Bundle IDs** `com.chelonelabs.chocolate` and `com.chelonelabs.chocolate.helper`: the helper's registration,
  its code-signing check, notifications, Login Items and settings are all tied to them.
- **The team ID** S6L7V2TJK3: the app and the helper only trust each other when both are signed by it.
- **Build numbers only go up** (`release.sh` uses a timestamp): Sparkle compares them.
- After an update the app restarts an older helper by itself (it compares build numbers), so users don't
  approve the helper again.
