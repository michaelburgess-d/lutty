#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

fail() {
    printf 'Lutty release: %s\n' "$*" >&2
    exit 1
}

repo=michaelburgess-d/lutty
tag=${1:-}
[[ $# == 1 && "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?$ ]] ||
    fail 'Usage: ./release.sh vMAJOR.MINOR.PATCH[-PRERELEASE]'
[[ $(uname -s) == Darwin ]] || fail 'Build releases on macOS.'
[[ -z $(git status --porcelain) ]] || fail 'Commit all release sources before building.'
command -v gh >/dev/null || fail 'Install and authenticate the GitHub CLI first.'

commit=$(git rev-parse HEAD)
gh api "repos/$repo/commits/$commit" --silent ||
    fail "Push commit $commit to $repo before releasing."
if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
    fail "Release $tag already exists."
fi

umask 022
mkdir -p dist/releases
output=$(mktemp -d "$PWD/dist/releases/$tag.XXXXXX")
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
LUTTY_VERSION="${tag#v}" LUTTY_BUILD_NUMBER="$(git rev-list --count "$commit")" \
    LUTTY_RELEASE_COMMIT="$commit" LUTTY_OUTPUT_DIR="$output" ./Scripts/build-app.sh

bundle="$output/Lutty.app"
[[ $(/usr/bin/lipo -archs "$bundle/Contents/MacOS/Lutty") == arm64 ]] ||
    fail 'Expected an arm64-only Lutty executable.'
/usr/bin/codesign --verify --deep --strict "$bundle"
printf 'Local app: %s\nOpen it with: open %q\n' "$bundle" "$bundle"
(
    cd "$output"
    /usr/bin/ditto -c -k --norsrc --keepParent Lutty.app Lutty.app.zip
    /usr/bin/shasum -a 256 Lutty.app.zip > Lutty.app.zip.sha256
    /usr/bin/ditto -x -k Lutty.app.zip "$scratch/unpacked"
    /usr/bin/codesign --verify --deep --strict "$scratch/unpacked/Lutty.app"
)

{
    printf '%s\n\n' 'Lutty for Apple silicon Macs running macOS 14 or later.'
    printf '%s\n' '### Install or update' '' 'Quit Lutty before updating.' '' '```sh'
    printf 'curl -fsSL https://github.com/%s/releases/download/%s/install.sh | sudo /bin/bash -s -- %s\n' "$repo" "$tag" "$tag"
    printf '%s\n' '```' ''
    printf '%s %s %s\n' 'The installer checks for Apple silicon and macOS 14 or later.' \
        'It verifies the archive SHA-256 checksum and requires an executable Lutty file, the expected bundle identifier, and an app version matching the release tag.' \
        'It signs Lutty ad hoc and verifies the staged signature before installing it in `/Applications`.'
} > "$output/release-notes.md"

git push "https://github.com/$repo.git" "$commit:refs/tags/$tag"
release_flags=(--verify-tag --latest)
if [[ "$tag" == *-* ]]; then
    release_flags=(--verify-tag --prerelease --latest=false)
fi
gh release create "$tag" --repo "$repo" "${release_flags[@]}" \
    --title "Lutty $tag" --notes-file "$output/release-notes.md" \
    "$output/Lutty.app.zip" "$output/Lutty.app.zip.sha256" install.sh
