#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

fail() {
    printf 'Lutty release: %s\n' "$*" >&2
    exit 1
}

repo=michaelburgess-d/lutty
tag=${1:-}
[[ $# == 1 && "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    fail 'Usage: ./release.sh vMAJOR.MINOR.PATCH'
[[ $(uname -s) == Darwin ]] || fail 'Build releases on macOS.'
[[ -z $(git status --porcelain) ]] || fail 'Commit all release sources before building.'
command -v gh >/dev/null || fail 'Install and authenticate the GitHub CLI first.'

commit=$(git rev-parse HEAD)
gh api "repos/$repo/commits/$commit" --silent ||
    fail "Push commit $commit to $repo before releasing."
if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
    fail "Release $tag already exists."
fi

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
umask 022
./Scripts/fetch-samples.sh
LUTTY_UNIVERSAL=1 LUTTY_VERSION="${tag#v}" LUTTY_BUILD_NUMBER="$(git rev-list --count "$commit")" \
    LUTTY_RELEASE_COMMIT="$commit" LUTTY_OUTPUT_DIR="$scratch" ./Scripts/build-app.sh

bundle="$scratch/Lutty.app"
for architecture in arm64 x86_64; do
    /usr/bin/lipo -verify_arch "$architecture" "$bundle/Contents/MacOS/Lutty"
done
/usr/bin/codesign --verify --deep --strict "$bundle"
(
    cd "$scratch"
    /usr/bin/ditto -c -k --norsrc --keepParent Lutty.app Lutty.app.zip
    /usr/bin/shasum -a 256 Lutty.app.zip > Lutty.app.zip.sha256
    /usr/bin/ditto -x -k Lutty.app.zip unpacked
    /usr/bin/codesign --verify --deep --strict unpacked/Lutty.app
)

{
    printf '%s\n\n' 'Lutty for Apple silicon and Intel Macs running macOS 14 or later.'
    printf '%s\n' '### Install or update' '' 'Quit Lutty before updating.' '' '```sh'
    printf '%s\n' 'installer=$(mktemp -t lutty-install)'
    printf 'curl --fail --silent --show-error --location "https://github.com/%s/releases/download/%s/install.sh" --output "$installer" && sudo /bin/bash "$installer" %s\n' "$repo" "$tag" "$tag"
    printf '%s\n' 'rm -f "$installer"' '```' ''
    printf '%s\n' 'The installer verifies the archive checksum, signs Lutty ad hoc on your Mac, and installs it in `/Applications`.'
} > "$scratch/release-notes.md"

git push "https://github.com/$repo.git" "$commit:refs/tags/$tag"
gh release create "$tag" --repo "$repo" --verify-tag --latest \
    --title "Lutty $tag" --notes-file "$scratch/release-notes.md" \
    "$scratch/Lutty.app.zip" "$scratch/Lutty.app.zip.sha256" install.sh
