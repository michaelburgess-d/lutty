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

work_tree_identity() {
    system_ruby -e '
        stat = File.lstat(ARGV.fetch(0))
        exit 1 unless stat.directory?
        birth = stat.birthtime
        puts [stat.dev, stat.ino, birth.to_i, birth.nsec].join(":")
    ' "$1"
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

# The verified app pins its own sample pack. Never replace a previous pack:
# an interrupted or offline update must leave existing sample projects usable.
verify_sample_files() (
    cd -P -- "$1" || exit 1
    [[ -f SHA256SUMS.txt && ! -L SHA256SUMS.txt && -d Samples && ! -L Samples ]] || exit 1
    /usr/bin/cmp -s SHA256SUMS.txt "$bundle/Contents/Resources/Samples.files.sha256" || exit 1
    /usr/bin/shasum -a 256 --check --status SHA256SUMS.txt
)

install_samples() {
    local root="$1" expected archive target unpacked identity previous=-
    expected=$(/bin/cat "$bundle/Contents/Resources/Samples.sha256") || return 1
    [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || return 1
    target="$root/$expected"
    if occupied "$root"; then
        [[ -d "$root" && ! -L "$root" && $(/usr/bin/stat -f '%u:%Lp' "$root") == "$EUID:755" ]] || return 1
    else
        /bin/mkdir -m 755 "$root" || return 1
    fi
    if occupied "$target"; then
        [[ -d "$target" && ! -L "$target" && $(/usr/bin/stat -f '%u:%Lp' "$target") == "$EUID:755" &&
           -f "$target/Samples.sha256" &&
           ! -L "$target/Samples.sha256" && $(/bin/cat "$target/Samples.sha256") == "$expected" ]] || return 1
        if verify_sample_files "$target"; then
            printf 'Reusing installed Lutty samples.\n'
            return 0
        fi
        previous=$(bundle_identity "$target") || return 1
    fi

    archive=Lutty-Samples.zip
    printf 'Downloading Lutty samples…\n'
    download --output "$work/$archive" "$assets/$archive" || return 1
    (
        cd "$work" || exit 1
        printf '%s  %s\n' "$expected" "$archive" | /usr/bin/shasum -a 256 --check --status
    ) || { printf 'Sample download failed SHA-256 verification.\n' >&2; return 1; }
    unpacked="$work/sample-pack"
    /usr/bin/ditto -x -k "$work/$archive" "$unpacked" || return 1
    verify_sample_files "$unpacked" || return 1
    printf '%s\n' "$expected" > "$unpacked/Samples.sha256" || return 1
    /bin/chmod -R u+rwX,go+rX "$unpacked" || return 1
    identity=$(bundle_identity "$unpacked") || return 1
    rename_directory "$unpacked" "$target" "$identity" "$previous"
}

empty_work_tree() (
    # Verify the inode after changing directory so recursive cleanup stays
    # inside the identified tree even if its name changes during deletion.
    cd -P -- "$work" || exit 1
    [[ $(work_tree_identity .) == "$1" ]] || exit 1
    shopt -s dotglob nullglob
    set -- ./*
    [[ $# == 0 ]] || /bin/rm -rf -- "$@"
)

recover_stage() (
    occupied "$stage" || exit 0
    private_directory "$stage" || fail "Unexpected occupant at $stage."
    local stage_id work_id expected_stage expected_work marker
    stage_id=$(work_tree_identity "$stage") || fail "Could not identify $stage."
    if [[ -n "${created_stage_id:-}" && "$stage_id" != "$created_stage_id" ]]; then
        fail "Installer staging changed at $stage. Its contents were kept."
    fi
    shopt -s dotglob nullglob
    for entry in "$stage"/*; do
        case "$entry" in
            "$work"|"$preparing_work") private_directory "$entry" || fail "Unexpected occupant at $entry." ;;
            "$work_owner") [[ -L "$entry" ]] || fail "Could not identify the work tree at $work. Check $entry." ;;
            "$receipt") [[ -f "$entry" && ! -L "$entry" ]] || fail "Unexpected occupant at $entry." ;;
            "$candidate") [[ -d "$entry" && ! -L "$entry" ]] || fail "Unexpected occupant at $entry." ;;
            *) fail "Unexpected occupant at $entry." ;;
        esac
    done

    # No payload is written to the provisional directory. The symlink records
    # both identities in a single operation before the work name is published.
    if occupied "$work_owner"; then
        marker=$(/usr/bin/readlink "$work_owner") || fail "Could not identify the work tree at $work."
        if [[ ! "$marker" =~ ^([0-9]+:[0-9]+:[0-9]+:[0-9]+)\.([0-9]+:[0-9]+:[0-9]+:[0-9]+)$ ]]; then
            fail "Could not identify the work tree at $work. Check $work_owner."
        fi
        expected_stage=${BASH_REMATCH[1]}
        expected_work=${BASH_REMATCH[2]}
        [[ "$stage_id" == "$expected_stage" ]] ||
            fail "Could not identify the work tree at $work. Its contents were kept."
    fi
    if occupied "$work"; then
        work_id=$(work_tree_identity "$work") || fail "Could not identify the work tree at $work."
        [[ "$work_id" == "${expected_work:-}" && "$work_id" == "${created_work_id:-$work_id}" ]] ||
            fail "Could not identify the work tree at $work. Its contents were kept."
    fi
    if occupied "$preparing_work"; then
        if occupied "$work" || { [[ -n "${expected_work:-}" ]] &&
            [[ $(work_tree_identity "$preparing_work") != "$expected_work" ]]; }; then
            fail "Could not identify the provisional work tree at $preparing_work. Its contents were kept."
        fi
        /bin/rmdir "$preparing_work" ||
            fail "Could not remove the provisional work tree at $preparing_work. Its contents were kept."
    fi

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
    if occupied "$candidate"; then
        [[ $(bundle_identity "$candidate") == "${staged_id:-}" ]] ||
            fail "The staged app changed at $candidate. Its contents were kept."
        /bin/rm -rf "$candidate" || fail "Could not finish cleaning the staged app at $candidate."
    fi
    if [[ -n "${work_id:-}" ]]; then
        [[ $(work_tree_identity "$stage") == "$stage_id" && $(work_tree_identity "$work") == "$work_id" ]] ||
            fail "The work tree changed at $work. Its contents were kept."
        empty_work_tree "$work_id" || fail "Could not finish cleaning the work tree at $work. Check its contents."
        [[ $(work_tree_identity "$work") == "$work_id" ]] ||
            fail "The work tree changed at $work. Its contents were kept."
        /bin/rmdir "$work" || fail "Could not finish cleaning the work tree at $work. Check its contents."
    fi
    /bin/rm -f "$receipt" "$work_owner" || fail "Could not retire installer records at $stage."
    /bin/rmdir "$stage" || fail "Could not finish cleaning $stage."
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

# Bash parses this whole block before acquiring the install lock or changing the app.
# This also holds when a download feeds the script to Bash on stdin.
{
    if [[ $# -gt 1 ]]; then
        fail 'Usage: install.sh [vMAJOR.MINOR.PATCH | latest]'
    fi
    [[ $(/usr/bin/uname -s) == Darwin ]] || fail 'Lutty requires macOS.'
    macos_version=$(/usr/bin/sw_vers -productVersion)
    [[ ${macos_version%%.*} -ge 14 ]] || fail 'Lutty requires macOS 14 or later.'
    # Query the hardware from a native process even if this shell is translated.
    [[ $(/usr/bin/arch -arm64 /usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null) == 1 ]] ||
        fail 'This Lutty installer requires an Apple silicon Mac.'

    applications=/Applications
    destination="$applications/Lutty.app"
    [[ -w "$applications" ]] || fail 'Run this installer with sudo to install into /Applications.'

    # Copied commands can carry invisible characters (such as U+2060 WORD
    # JOINER or a non-breaking space) after `-s`. Valid tags are plain ASCII,
    # so drop everything else, and treat "latest" like no tag.
    tag=$(LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9.-' <<< "${1:-}")
    [[ "$tag" == latest ]] && tag=
    if [[ -n "$tag" && ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?$ ]]; then
        fail 'Expected a release tag such as v0.1.0 or v1.0.0-rc1.'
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
    preparing_work="$stage/preparing-work"
    work_owner="$stage/work.owner"
    candidate="$stage/Lutty.app"
    receipt="$stage/swap.receipt"
    recover_stage
    /bin/mkdir "$stage"
    created_stage_id=$(work_tree_identity "$stage") || fail "Could not identify $stage."
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    /bin/mkdir "$preparing_work"
    created_work_id=$(work_tree_identity "$preparing_work") || fail "Could not identify $preparing_work."
    /bin/ln -s "$created_stage_id.$created_work_id" "$work_owner"
    rename_directory "$preparing_work" "$work" "$(bundle_identity "$preparing_work")" -
    [[ $(work_tree_identity "$work") == "$created_work_id" ]] || fail "The work tree changed at $work."
    recover_legacy_stage

    releases=https://github.com/michaelburgess-d/lutty/releases
    if [[ -z "$tag" ]]; then
        latest_url=$(download --output /dev/null --write-out '%{url_effective}' "$releases/latest")
        [[ "$latest_url" == "$releases/tag/"* ]] || fail 'Could not find the latest Lutty release.'
        tag=${latest_url#"$releases/tag/"}
    fi
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?$ ]] || fail 'Expected a release tag such as v0.1.0 or v1.0.0-rc1.'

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

    if ! install_samples "/Library/Application Support/Lutty"; then
        printf 'Optional samples unavailable. Rerun this installer to retry.\n' >&2
    fi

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
}
