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

occupied() {
    [[ -e "$1" || -L "$1" ]]
}

private_directory() {
    [[ -d "$1" && ! -L "$1" && $(/usr/bin/stat -f '%u:%Lp' "$1") == "$EUID:700" ]]
}

is_lutty_app() {
    [[ -d "$1" && ! -L "$1" &&
        $(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null) == "$bundle_id" ]]
}

bundle_identity() {
    [[ -d "$1" && ! -L "$1" ]] && /usr/bin/stat -f '%d:%i' "$1"
}

system_ruby() {
    /usr/bin/env -u RUBYOPT -u RUBYLIB /usr/bin/ruby --disable-gems "$@"
}

rename_directory() {
    # Use Darwin's exact-path rename from the system Ruby. mv can move a
    # bundle *into* an occupied directory and can fall back to copying.
    system_ruby -rfiddle - "$@" <<'RUBY'
source, target, source_id, target_id = ARGV

def identity(path)
  stat = File.lstat(path)
  "#{stat.dev}:#{stat.ino}" if stat.directory?
rescue Errno::ENOENT
  nil
end

abort "Lutty installer: #{source} changed before publication." unless identity(source) == source_id
swap = target_id != "-"
if swap && identity(target) != target_id
  abort "Lutty installer: #{target} changed before publication."
end

rename = Fiddle::Function.new(Fiddle::Handle::DEFAULT["renamex_np"],
                              [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT],
                              Fiddle::TYPE_INT)
flags = swap ? 0x02 : 0x04 # RENAME_SWAP or RENAME_EXCL
if rename.call(source, target, flags) != 0
  message = SystemCallError.new(Fiddle.last_error).message
  abort "Lutty installer: could not move #{source} to #{target}: #{message}"
end
RUBY
}

recover_stage() (
    occupied "$stage" || exit 0
    private_directory "$stage" || fail "Unexpected occupant at $stage."
    shopt -s dotglob nullglob
    for entry in "$stage"/*; do
        case "$entry" in
            "$work") private_directory "$entry" || fail "Unexpected occupant at $entry." ;;
            "$receipt") [[ -f "$entry" && ! -L "$entry" ]] || fail "Unexpected occupant at $entry." ;;
            "$candidate") [[ -d "$entry" && ! -L "$entry" ]] || fail "Unexpected occupant at $entry." ;;
            *) fail "Unexpected occupant at $entry." ;;
        esac
    done

    if occupied "$candidate"; then
        local new_id previous_id staged_id
        [[ -f "$receipt" ]] && read -r new_id previous_id < "$receipt" ||
            fail "Could not identify the staged app at $candidate."
        staged_id=$(bundle_identity "$candidate") ||
            fail "Could not identify the staged app at $candidate."
        if [[ "$staged_id" == "$previous_id" ]]; then
            if ! occupied "$destination" && is_lutty_app "$candidate"; then
                rename_directory "$candidate" "$destination" "$previous_id" - ||
                    fail "Previous Lutty installation saved at $candidate."
            elif [[ $(bundle_identity "$destination") != "$new_id" ]]; then
                fail "Previous Lutty installation saved at $candidate. Check $destination."
            fi
        elif [[ "$staged_id" != "$new_id" ]]; then
            fail "Could not identify the staged app at $candidate."
        fi
    fi

    # Keep the receipt until the staged app is gone, including across an
    # interruption while removing a large displaced app.
    /bin/rm -rf "$candidate" "$work" || exit 1
    /bin/rm -f "$receipt" || exit 1
    /bin/rmdir "$stage"
)

recover_legacy_stage() (
    local legacy="$applications/.lutty-install.lock"
    occupied "$legacy" || exit 0
    private_directory "$legacy" || fail "Unexpected occupant at $legacy."
    local previous="$legacy/previous.app" pending="$legacy/Lutty.app"
    if occupied "$previous"; then
        is_lutty_app "$previous" || fail "Could not identify the previous app at $previous."
        if ! occupied "$destination"; then
            rename_directory "$previous" "$destination" "$(bundle_identity "$previous")" -
        elif ! is_lutty_app "$destination" || occupied "$pending"; then
            fail "Previous Lutty installation saved at $previous. Check $destination."
        fi
    fi

    shopt -s dotglob nullglob
    for entry in "$legacy"/*; do
        case "$entry" in
            "$previous"|"$pending") ;;
            *) fail "Unexpected occupant at $entry." ;;
        esac
    done
    if occupied "$pending" && ! is_lutty_app "$pending"; then
        [[ -d "$pending" && ! -L "$pending" ]] || fail "Unexpected occupant at $pending."
        # An interrupted copy might not have written the plist. An
        # unidentified nonempty directory can stay while we stage separately.
        if ! /bin/rmdir "$pending" 2>/dev/null; then
            printf 'Unidentified contents kept at %s\n' "$pending" >&2
            exit 0
        fi
    fi
    # Retire the legacy directory as a unit so cleanup can be interrupted
    # without making its remaining bundles look like a new legacy upgrade.
    rename_directory "$legacy" "$work/legacy" "$(bundle_identity "$legacy")" -
)

cleanup() {
    local status=$?
    recover_stage || {
        [[ "$status" != 0 ]] || status=1
    }
    exit "$status"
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

tag=${1:-}
if [[ -n "$tag" && ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    fail 'Expected a release tag such as v0.1.0.'
fi

# Lock the Applications directory inode itself. The kernel releases the
# lease when the last inherited descriptor closes, even after SIGKILL.
exec 9<"$applications"
system_ruby -e 'exit(File.for_fd(9).flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 1)' ||
    fail "Could not lock $applications. Check for another Lutty installation in progress."
bundle_id=com.michaelburgess-d.lutty
umask 077
stage="$applications/.lutty-install-stage"
work="$stage/work"
candidate="$stage/Lutty.app"
receipt="$stage/swap.receipt"
recover_stage
/bin/mkdir "$stage"
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
/bin/mkdir "$work"
recover_legacy_stage

releases=https://github.com/michaelburgess-d/lutty/releases
if [[ -z "$tag" ]]; then
    latest_url=$(download --output /dev/null --write-out '%{url_effective}' "$releases/latest")
    [[ "$latest_url" == "$releases/tag/"* ]] || fail 'Could not find the latest Lutty release.'
    tag=${latest_url#"$releases/tag/"}
fi
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail 'Expected a release tag such as v0.1.0.'

archive=Lutty.app.zip
assets="$releases/download/$tag"
printf 'Downloading Lutty %s…\n' "$tag"
download --output "$work/$archive.sha256" "$assets/$archive.sha256"
read -r checksum filename < "$work/$archive.sha256"
[[ "$checksum" =~ ^[0-9a-f]{64}$ && "$filename" == "$archive" ]] ||
    fail 'The release checksum file is invalid.'
download --output "$work/$archive" "$assets/$archive"
(
    cd "$work"
    printf '%s  %s\n' "$checksum" "$archive" | /usr/bin/shasum -a 256 --check --status
) || fail 'The app download did not match its SHA-256 checksum.'

/usr/bin/ditto -x -k "$work/$archive" "$work/unpacked"
bundle="$work/unpacked/Lutty.app"
plist="$bundle/Contents/Info.plist"
[[ -x "$bundle/Contents/MacOS/Lutty" ]] && is_lutty_app "$bundle" &&
    [[ $(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist") == "${tag#v}" ]] ||
    fail 'The archive does not contain the expected Lutty app.'

/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/ditto --noacl "$bundle" "$work/Lutty.app"
/usr/bin/codesign --verify --deep --strict "$work/Lutty.app"

previous_id=-
if occupied "$destination"; then
    is_lutty_app "$destination" || fail "$destination exists and is not a Lutty app bundle."
    previous_id=$(bundle_identity "$destination")
fi
new_id=$(bundle_identity "$work/Lutty.app")
printf '%s %s\n' "$new_id" "$previous_id" > "$receipt"
rename_directory "$work/Lutty.app" "$candidate" "$new_id" -

# Exchange both bundles in one same-volume operation. An interrupted
# upgrade keeps either the old app or the verified new app at its name.
rename_directory "$candidate" "$destination" "$new_id" "$previous_id"
recover_stage
trap - EXIT
printf 'Installed Lutty %s at %s\n' "$tag" "$destination"
