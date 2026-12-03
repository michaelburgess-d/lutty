#!/bin/bash
set -euo pipefail

fail() {
    printf 'Lutty installer: %s\n' "$*" >&2
    exit 1
}

download() {
    /usr/bin/curl --disable --proto '=https' --proto-redir '=https' \
        --fail --silent --show-error --location --retry 2 "$@"
}

if [[ $# -gt 1 ]]; then
    fail 'Usage: install.sh [vMAJOR.MINOR.PATCH]'
fi
[[ $(/usr/bin/uname -s) == Darwin ]] || fail 'Lutty requires macOS.'
macos_version=$(/usr/bin/sw_vers -productVersion)
[[ ${macos_version%%.*} -ge 14 ]] || fail 'Lutty requires macOS 14 or later.'

applications=/Applications
destination="$applications/Lutty.app"
[[ -w "$applications" ]] || fail 'Run this installer with sudo to install into /Applications.'

releases=https://github.com/michaelburgess-d/lutty/releases
tag=${1:-}
if [[ -z "$tag" ]]; then
    latest_url=$(download --output /dev/null --write-out '%{url_effective}' "$releases/latest")
    [[ "$latest_url" == "$releases/tag/"* ]] || fail 'Could not find the latest Lutty release.'
    tag=${latest_url#"$releases/tag/"}
fi
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail 'Expected a release tag such as v0.1.0.'

umask 077
scratch=$(/usr/bin/mktemp -d /tmp/lutty-install.XXXXXXXX)
stage="$applications/.lutty-install.lock"
stage_created=0

cleanup() {
    local status=$?
    if [[ "$stage_created" == 1 ]]; then
        if [[ "$status" != 0 && -d "$stage/previous.app" ]]; then
            if [[ -e "$destination" || -L "$destination" ]] ||
                ! /bin/mv -h "$stage/previous.app" "$destination"; then
                printf 'Previous Lutty installation saved at %s\n' "$stage/previous.app" >&2
                /bin/rm -rf "$scratch"
                return
            fi
        fi
        /bin/rm -rf "$stage"
    fi
    /bin/rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

archive=Lutty.app.zip
assets="$releases/download/$tag"
printf 'Downloading Lutty %s…\n' "$tag"
download --output "$scratch/$archive.sha256" "$assets/$archive.sha256"
read -r checksum filename < "$scratch/$archive.sha256"
[[ "$checksum" =~ ^[0-9a-f]{64}$ && "$filename" == "$archive" ]] ||
    fail 'The release checksum file is invalid.'
download --output "$scratch/$archive" "$assets/$archive"
(
    cd "$scratch"
    printf '%s  %s\n' "$checksum" "$archive" | /usr/bin/shasum -a 256 --check --status
) || fail 'The app download did not match its SHA-256 checksum.'

/usr/bin/ditto -x -k "$scratch/$archive" "$scratch/unpacked"
bundle="$scratch/unpacked/Lutty.app"
plist="$bundle/Contents/Info.plist"
bundle_id=com.michaelburgess-d.lutty
[[ -d "$bundle" && ! -L "$bundle" && -x "$bundle/Contents/MacOS/Lutty" &&
    $(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$plist") == "$bundle_id" &&
    $(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist") == "${tag#v}" ]] ||
    fail 'The archive does not contain the expected Lutty app.'

/usr/bin/codesign --force --sign - "$bundle"
/bin/mkdir "$stage" || fail "Could not create $stage. Check for another Lutty installation in progress."
stage_created=1
/usr/bin/ditto --noacl "$bundle" "$stage/Lutty.app"
/usr/bin/codesign --verify --deep --strict "$stage/Lutty.app"

if [[ -e "$destination" || -L "$destination" ]]; then
    [[ -d "$destination" && ! -L "$destination" &&
        $(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$destination/Contents/Info.plist") == "$bundle_id" ]] ||
        fail "$destination exists and is not a Lutty app bundle."
    /bin/mv -h "$destination" "$stage/previous.app"
fi
/bin/mv -h "$stage/Lutty.app" "$destination"
printf 'Installed Lutty %s at %s\n' "$tag" "$destination"
