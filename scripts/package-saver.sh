#!/usr/bin/env bash
# Package an already-built screen saver. Only release builds opt into
# Developer ID signing. Keep local builds and dry runs independent of Apple.
set -euo pipefail
umask 077

bundle=platform/macos/build/Gibson.saver
archive=dist/Gibson.saver.zip
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/gibson.XXXXXX")
keychain="$work/signing.keychain-db"
original_keychains=()
cleanup() {
    if (( ${#original_keychains[@]} )); then
        security list-keychains -d user -s "${original_keychains[@]}" || true
    fi
    if [[ -e "$keychain" ]]; then
        security delete-keychain "$keychain" || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT

case "${MACOS_NOTARIZE:-false}" in
    false) echo "Packaging an ad-hoc screen saver" ;;
    true)
        : "${MACOS_CERTIFICATE_BASE64:?Missing Developer ID Application certificate}"
        : "${MACOS_CERTIFICATE_PASSWORD:?Missing certificate password}"
        : "${ASC_KEY_BASE64:?Missing App Store Connect team key}"
        : "${ASC_KEY_ID:?Missing team key ID}"
        : "${ASC_ISSUER_ID:?Missing team issuer ID}"

        printf '%s' "$MACOS_CERTIFICATE_BASE64" | base64 -D > "$work/signing.p12"
        printf '%s' "$ASC_KEY_BASE64" | base64 -D > "$work/key.p8"
        unset MACOS_CERTIFICATE_BASE64 ASC_KEY_BASE64
        # codesign consults the user search list even with --keychain.
        security list-keychains -d user > "$work/search-list"
        while IFS= read -r path; do
            [[ -z "$path" ]] || original_keychains+=("$path")
        done < <(sed -E 's/^[[:space:]]*"//; s/"$//' "$work/search-list")
        if (( ! ${#original_keychains[@]} )); then
            echo "No user keychain search list found" >&2
            exit 1
        fi
        password=$(openssl rand -hex 32)
        security create-keychain -p "$password" "$keychain"
        security unlock-keychain -p "$password" "$keychain"
        security list-keychains -d user -s "$keychain" "${original_keychains[@]}"
        security import "$work/signing.p12" -k "$keychain" -P "$MACOS_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
        unset MACOS_CERTIFICATE_PASSWORD
        security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null
        identity=$(security find-identity -v -p codesigning "$keychain" |
            awk '/"Developer ID Application: / {print $2}')
        if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
            echo "Expected one valid Developer ID Application identity" >&2
            exit 1
        fi
        codesign --force --keychain "$keychain" --sign "$identity" --options runtime --timestamp "$bundle"
        codesign --verify --strict --all-architectures "$bundle"

        # Apple accepts a ZIP, but the ticket must be attached to the bundle.
        ditto -c -k --sequesterRsrc --keepParent "$bundle" "$work/submission.zip"
        auth=(--key "$work/key.p8" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
        # Keep the submission ID in the log so a slow review can be checked
        # without sending a second copy to Apple.
        xcrun notarytool submit "$work/submission.zip" "${auth[@]}" \
            --no-wait --output-format json > "$work/submitted.json"
        submission=$(plutil -extract id raw "$work/submitted.json")
        echo "Apple notarization submission $submission"
        xcrun notarytool wait "$submission" "${auth[@]}" \
            --timeout 4h --output-format json > "$work/result.json"
        xcrun notarytool log "$submission" "${auth[@]}"
        if [[ $(plutil -extract status raw "$work/result.json") != Accepted ]]; then
            echo "Apple did not accept the screen saver" >&2
            exit 1
        fi
        xcrun stapler staple "$bundle"
        ;;
    *) echo "MACOS_NOTARIZE must be true or false" >&2; exit 1 ;;
esac

# Verify the same bytes a user will extract, including the stapled ticket.
ditto -c -k --sequesterRsrc --keepParent "$bundle" "$work/Gibson.saver.zip"
ditto -x -k "$work/Gibson.saver.zip" "$work/check"
copy="$work/check/Gibson.saver"
codesign --verify --strict --all-architectures "$copy"
if [[ ${MACOS_NOTARIZE:-false} == true ]]; then
    xcrun stapler validate "$copy"
    if command -v gktool >/dev/null; then
        gktool scan "$copy"
    fi
fi
mkdir -p dist
mv "$work/Gibson.saver.zip" "$archive"
