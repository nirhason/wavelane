# Making a release

Nothing below is public until the last step, which is done on GitHub by hand.

## Once, before the first release

1. **Back up the update key.** It is in this Mac's Keychain only (account
   `dev.wavelane.app`). This writes it to a file:

       build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account dev.wavelane.app -x "$HOME/Desktop/wavelane-update-key.txt"

   Put its contents in a password manager and delete the file. Whoever has it
   can sign updates for Wavelane; it never goes into the repository.
   Always name the account: without it the tool uses the key of the owner's
   other app.
2. **Create the GitHub repository**, public (the app cannot read the feed of a
   private one), push `main`, and write its `owner/name` after
   `SC_GITHUB_REPOSITORY =` in `Config/Product.xcconfig`.

## Every release

1. `Scripts/release.sh --set-version 1.1`. A version to try first is called
   `1.1-beta.1`; it is released like any other, so that those who have it are
   offered the next beta and then the finished version.
2. Write `docs/releases/1.1.md`: what changed, for those who use the app, not
   for those who read the code. Say which bug was fixed; for a security fix
   say only "Security improvements" until most have updated.
3. Commit both and push.
4. `Scripts/release.sh` says what is still missing.
5. `Scripts/release.sh build` builds, signs, has Apple notarize, and leaves
   the disk image and the feed in `dist/release`. Try that disk image.
6. `Scripts/release.sh draft` puts them on GitHub as a draft.
7. On GitHub, read the draft and publish it as the latest release. From then
   on every Wavelane finds it within a day.

Every release must carry its `appcast.xml`, and no release that people should
not get may be "latest": mark it as a pre-release.

`Scripts/release.sh practice` does all that needs neither Apple nor GitHub.
