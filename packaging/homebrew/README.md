# The Gibson on Homebrew

```sh
brew install --cask paulkiernan/tap/gibson-screensaver
```

The [live cask](https://github.com/paulkiernan/homebrew-tap/blob/main/Casks/gibson-screensaver.rb)
installs `Gibson.saver` in `~/Library/Screen Savers/`. See the
[macOS instructions](../../README.md#macos) for ad-hoc builds such as 2.1.2.
[Homebrew trust](https://docs.brew.sh/Tap-Trust) authorizes the cask's Ruby
code. Gatekeeper evaluates the downloaded bundle separately.

## Publishing a release

Push a bare semver tag matching the workspace version in [Cargo.toml](../../Cargo.toml).
The [tap workflow](https://github.com/paulkiernan/homebrew-tap/actions/workflows/update.yml)
checks GitHub's latest stable release daily at 09:23 UTC. For an immediate
update, run the workflow manually after publication.

```sh
gh workflow run update.yml -R paulkiernan/homebrew-tap
```

The tap checks the archive against `SHA256SUMS`, verifies the bundle identity,
version, architecture, deployment target and signature, then updates its own
cask. A notarized build must also pass `stapler validate`. The updater removes
the quarantine instructions at that point and refuses later ad-hoc builds.
Use a new version for changed bytes. The same tag with a new checksum fails.

The tap owns the cask. There is no second version pin or write token to
maintain in this repository. If GitHub pauses the schedule after inactivity,
re-enable it in the tap's Actions tab and run it manually.

## Enable Apple notarization

The workflow currently supports ad-hoc builds so anyone can build from source.
To sign a release, use an Apple Developer Program team with a **Developer ID
Application** certificate and private key. Export that identity as a
password-protected `.p12` in Keychain Access and obtain an App Store Connect
**team** API key for the same team. Keep both files outside the checkout.

From a Mac with the GitHub CLI authenticated to this repository, store the
[Actions secrets](https://github.com/paulkiernan/gibson-screensaver/settings/secrets/actions).
The commands without a pipe prompt for the value.

```sh
base64 -i /path/to/DeveloperID.p12 | gh secret set MACOS_CERTIFICATE_BASE64
gh secret set MACOS_CERTIFICATE_PASSWORD
base64 -i /path/to/AuthKey.p8 | gh secret set ASC_KEY_BASE64
gh secret set ASC_KEY_ID
gh secret set ASC_ISSUER_ID
gh workflow run release.yml --ref main -f dry_run=true -f test_notarization=true
```

An ordinary dry run packages ad-hoc. The explicit signing test above sends
the universal saver to Apple and verifies the stapled ticket without creating
a release or touching the tap. After it passes, run
`gh variable set MACOS_NOTARIZE --body true` to sign published releases.
Publication requires signing. Missing credentials or failed checks stop the release.

[Release](../../.github/workflows/release.yml) calls
[package-saver.sh](../../scripts/package-saver.sh) after checking both slices.
The script signs with the hardened runtime and a secure timestamp, submits
the ZIP to Apple, checks for acceptance, staples the ticket to the saver,
repackages it and verifies the extracted copy. The desktop executable in
the separate tarball remains ad-hoc signed.

See [Apple's notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)
and [GitHub's certificate setup](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications).

## Official catalogue

The tap's Actions summary reports notarization and the upstream project's
stars, forks and watchers. Homebrew normally expects **225 stars, 90 forks
or 90 watchers** for an owner submission. An independent submission normally
needs **75 stars, 30 forks or 30 watchers**. Review the
[acceptance policy](https://docs.brew.sh/Package-Acceptance-Policy#notability)
and [cask requirements](https://docs.brew.sh/Acceptable-Casks) before filing.

1. Search [previous proposals](https://github.com/Homebrew/homebrew-cask/pulls?q=is%3Apr+gibson-screensaver).
   Check the latest release on the current macOS with quarantine intact.
2. From a clean test Mac, follow the [Homebrew contribution guide](https://docs.brew.sh/Adding-Software-to-Homebrew)
   to prepare a branch in `Homebrew/homebrew-cask`. Copy the live cask to
   `Casks/g/gibson-screensaver.rb` and remove the personal tap's caveats.
3. Run the checks below. Between install and uninstall, select **The Gibson**
   in System Settings and verify the preview and the full-screen saver.

```sh
export HOMEBREW_NO_INSTALL_FROM_API=1
brew install --cask homebrew/cask/gibson-screensaver
brew uninstall --cask homebrew/cask/gibson-screensaver
brew livecheck --cask homebrew/cask/gibson-screensaver
brew audit --new --cask homebrew/cask/gibson-screensaver
brew style --cask homebrew/cask/gibson-screensaver
brew lgtm --online
```

4. Submit the cask with the test results and the required AI disclosure.
   Keep the personal tap available until Homebrew accepts the submission.
