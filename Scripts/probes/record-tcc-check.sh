#!/bin/bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: Scripts/record-tcc-check.sh [OPTIONS] [APP_BUNDLE]

Inspect Lutty.app bundle signing, designated requirement stability, and macOS
Screen Recording TCC readiness without triggering interactive GUI prompts.

Options:
  --app PATH           Path to Lutty.app (default: dist/Lutty.app or /Applications/Lutty.app)
  --cli PATH           Path to lutty-cli (default: auto-detected in dist/ or .build/)
  --display ID         Optional display ID to pass to `record screen-preview --check`
  --window ID          Optional window ID to pass to `record screen-preview --check`
  --app-id BUNDLE_ID   Optional target app bundle ID to pass to `record screen-preview --check`
  --json               Print machine-readable JSON summary
  --strict             Exit non-zero if ad-hoc signed or Screen Recording TCC is not authorized
  -h, --help           Show this help message
EOF
}

cd "$(dirname "$0")/.."

app_bundle=${LUTTY_APP_BUNDLE:-}
cli_bin=${LUTTY_CLI_BIN:-}
target_display=
target_window=
target_app_id=
json_mode=0
strict_mode=0

while (($# > 0)); do
    case "$1" in
        --app)
            [[ $# -ge 2 ]] || { printf 'Missing value for --app\n' >&2; exit 2; }
            app_bundle=$2
            shift 2
            ;;
        --cli)
            [[ $# -ge 2 ]] || { printf 'Missing value for --cli\n' >&2; exit 2; }
            cli_bin=$2
            shift 2
            ;;
        --display)
            [[ $# -ge 2 ]] || { printf 'Missing value for --display\n' >&2; exit 2; }
            target_display=$2
            shift 2
            ;;
        --window)
            [[ $# -ge 2 ]] || { printf 'Missing value for --window\n' >&2; exit 2; }
            target_window=$2
            shift 2
            ;;
        --app-id)
            [[ $# -ge 2 ]] || { printf 'Missing value for --app-id\n' >&2; exit 2; }
            target_app_id=$2
            shift 2
            ;;
        --json)
            json_mode=1
            shift
            ;;
        --strict)
            strict_mode=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            printf 'Unknown option: %s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
        *)
            if [[ -z "$app_bundle" ]]; then
                app_bundle=$1
                shift
            else
                printf 'Unexpected argument: %s\n' "$1" >&2
                exit 2
            fi
            ;;
    esac
done

if [[ -z "$app_bundle" ]]; then
    if [[ -d "$PWD/dist/Lutty.app" ]]; then
        app_bundle="$PWD/dist/Lutty.app"
    elif [[ -d "/Applications/Lutty.app" ]]; then
        app_bundle="/Applications/Lutty.app"
    else
        app_bundle="$PWD/dist/Lutty.app"
    fi
fi

if [[ -z "$cli_bin" ]]; then
    for candidate in \
        "$PWD/.build/debug/lutty-cli" \
        "$PWD/dist/lutty-cli" \
        "$PWD/.build/release/lutty-cli"; do
        if [[ -x "$candidate" ]]; then
            cli_bin=$candidate
            break
        fi
    done
fi

bundle_exists=0
bundle_id="com.michaelburgess-d.lutty"
bundle_version=""
bundle_build=""
camera_usage_present=0
mic_usage_present=0
codesign_valid=0
codesign_adhoc=0
signing_stability="missing"
team_identifier=""
authority_summary=""
designated_requirement=""
codesign_verbose=""

if [[ -d "$app_bundle" ]]; then
    bundle_exists=1
    info_plist="$app_bundle/Contents/Info.plist"
    if [[ -f "$info_plist" ]]; then
        bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info_plist" 2>/dev/null || printf '%s' "$bundle_id")
        bundle_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info_plist" 2>/dev/null || true)
        bundle_build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$info_plist" 2>/dev/null || true)
        if /usr/libexec/PlistBuddy -c 'Print :NSCameraUsageDescription' "$info_plist" >/dev/null 2>&1; then
            camera_usage_present=1
        fi
        if /usr/libexec/PlistBuddy -c 'Print :NSMicrophoneUsageDescription' "$info_plist" >/dev/null 2>&1; then
            mic_usage_present=1
        fi
    fi

    if /usr/bin/codesign --verify --strict "$app_bundle" >/dev/null 2>&1; then
        codesign_valid=1
    fi
    codesign_verbose=$(/usr/bin/codesign -dv --verbose=4 "$app_bundle" 2>&1 || true)
    designated_requirement=$(/usr/bin/codesign -dr - "$app_bundle" 2>&1 || true)

    team_identifier=$(printf '%s\n' "$codesign_verbose" | awk -F= '/^TeamIdentifier=/{print $2; exit}')
    authority_summary=$(printf '%s\n' "$codesign_verbose" | awk -F= '/^Authority=/{print $2; exit}')

    if printf '%s\n' "$codesign_verbose" | grep -q '^Signature=adhoc'; then
        codesign_adhoc=1
        signing_stability="ad-hoc-volatile"
    elif [[ -n "$authority_summary" && -n "$team_identifier" && "$team_identifier" != "not set" ]]; then
        signing_stability="stable-identity"
    elif printf '%s\n' "$designated_requirement" | grep -q 'cdhash '; then
        codesign_adhoc=1
        signing_stability="cdhash-pinned"
    elif [[ $codesign_valid -eq 1 ]]; then
        signing_stability="signed-custom"
    else
        signing_stability="unsigned-or-invalid"
    fi
fi

cli_available=0
devices_json=""
screen_preview_json=""
screen_permission="unknown"
camera_permission="unknown"
microphone_permission="unknown"

if [[ -n "$cli_bin" && -x "$cli_bin" ]]; then
    cli_available=1
    devices_json=$("$cli_bin" record devices 2>/dev/null || true)

    preview_cmd=("$cli_bin" record screen-preview --check)
    if [[ -n "$target_display" ]]; then
        preview_cmd+=(--display "$target_display")
    fi
    if [[ -n "$target_window" ]]; then
        preview_cmd+=(--window "$target_window")
    fi
    if [[ -n "$target_app_id" ]]; then
        preview_cmd+=(--app "$target_app_id")
    fi
    screen_preview_json=$("${preview_cmd[@]}" 2>/dev/null || true)

    if command -v python3 >/dev/null 2>&1; then
        parsed_perms=$(python3 - "$devices_json" "$screen_preview_json" <<'PY'
import json, sys
perms = {}
for raw in sys.argv[1:]:
    if not raw.strip():
        continue
    try:
        payload = json.loads(raw)
        res = payload.get("result") or {}
        if isinstance(res.get("permissions"), dict):
            perms.update(res["permissions"])
    except Exception:
        pass
print(perms.get("camera", "unknown"))
print(perms.get("microphone", "unknown"))
print(perms.get("screen", "unknown"))
PY
)
        camera_permission=$(printf '%s\n' "$parsed_perms" | sed -n '1p')
        microphone_permission=$(printf '%s\n' "$parsed_perms" | sed -n '2p')
        screen_permission=$(printf '%s\n' "$parsed_perms" | sed -n '3p')
    fi
fi

if [[ $json_mode -eq 1 ]]; then
    python3 - \
        "$app_bundle" "$bundle_exists" "$bundle_id" "$bundle_version" "$bundle_build" \
        "$camera_usage_present" "$mic_usage_present" "$codesign_valid" "$codesign_adhoc" \
        "$signing_stability" "$team_identifier" "$authority_summary" "$designated_requirement" \
        "$cli_bin" "$cli_available" "$camera_permission" "$microphone_permission" "$screen_permission" \
        "$devices_json" "$screen_preview_json" <<'PY'
import json, sys

(
    app_bundle, bundle_exists, bundle_id, bundle_version, bundle_build,
    camera_usage, mic_usage, codesign_valid, codesign_adhoc,
    signing_stability, team_id, authority, designated_req,
    cli_bin, cli_available, cam_perm, mic_perm, screen_perm,
    devices_raw, preview_raw
) = sys.argv[1:]

def maybe_json(text):
    text = text.strip()
    if not text:
        return None
    try:
        return json.loads(text)
    except Exception:
        return {"raw": text}

report = {
    "appBundle": {
        "path": app_bundle,
        "exists": bundle_exists == "1",
        "bundleIdentifier": bundle_id,
        "version": bundle_version or None,
        "build": bundle_build or None,
        "hasCameraUsageDescription": camera_usage == "1",
        "hasMicrophoneUsageDescription": mic_usage == "1",
    },
    "codesign": {
        "valid": codesign_valid == "1",
        "adHoc": codesign_adhoc == "1",
        "stability": signing_stability,
        "teamIdentifier": team_id or None,
        "authority": authority or None,
        "designatedRequirement": designated_req.strip() or None,
    },
    "cli": {
        "path": cli_bin or None,
        "available": cli_available == "1",
        "tccScope": "cli-host-process",
        "tccScopeNote": (
            "Permissions reported here belong to the CLI / host-terminal process running lutty-cli, "
            "NOT Lutty.app's app bundle TCC entry. Verify Lutty.app permissions inside Lutty.app > Record > Permissions."
        ),
        "permissions": {
            "camera": cam_perm,
            "microphone": mic_perm,
            "screen": screen_perm,
        },
        "devices": maybe_json(devices_raw),
        "screenPreviewCheck": maybe_json(preview_raw),
    },
    "tccGuidance": {
        "resetCommand": f"tccutil reset ScreenCapture {bundle_id}",
        "systemSettingsURL": "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
        "relaunchRequiredAfterGrant": True,
        "cliVsAppNote": (
            "macOS tracks Screen Recording TCC separately for Terminal/CLI processes and Lutty.app. "
            "CLI authorization does not imply Lutty.app is authorized, and vice versa."
        ),
        "adHocWarning": (
            "Ad-hoc signing changes the binary cdhash on every rebuild, which can invalidate macOS Screen Recording TCC approvals. "
            "Use LUTTY_CODESIGN_IDENTITY=\"Developer ID Application: ...\" for stable TCC persistence."
        ),
    },
}
print(json.dumps(report, indent=2, sort_keys=True))
PY
else
    printf '=== Lutty Record TCC & Signing Diagnostics ===\n'
    printf 'App bundle:        %s\n' "$app_bundle"
    if [[ $bundle_exists -eq 1 ]]; then
        printf 'Bundle ID:         %s\n' "$bundle_id"
        printf 'Version / Build:   %s (%s)\n' "${bundle_version:-unknown}" "${bundle_build:-unknown}"
        printf 'Info.plist keys:   Camera=%s Microphone=%s\n' \
            "$([[ $camera_usage_present -eq 1 ]] && printf 'present' || printf 'MISSING')" \
            "$([[ $mic_usage_present -eq 1 ]] && printf 'present' || printf 'MISSING')"
        printf 'Codesign verify:   %s\n' "$([[ $codesign_valid -eq 1 ]] && printf 'PASS' || printf 'FAIL')"
        printf 'Signing stability: %s (Team=%s, Authority=%s)\n' \
            "$signing_stability" "${team_identifier:-none}" "${authority_summary:-ad-hoc}"
        printf '\n--- codesign -dv --verbose=4 ---\n%s\n' "$codesign_verbose"
        printf '\n--- Designated Requirement (codesign -dr -) ---\n%s\n' "$designated_requirement"
    else
        printf 'Status:            App bundle not found (build with Scripts/build-app.sh to inspect signing).\n'
    fi

    printf '\n--- CLI / Host-Terminal Process Permission & Screen Preview Probe ---\n'
    printf 'NOTE:              These permissions reflect the CLI / host-terminal process, NOT Lutty.app.\n'
    printf '                   Verify Lutty.app TCC state inside Lutty.app > Record > Permissions.\n'
    if [[ $cli_available -eq 1 ]]; then
        printf 'CLI binary:        %s\n' "$cli_bin"
        printf 'CLI/host perms:    camera=%s microphone=%s screen=%s\n' \
            "$camera_permission" "$microphone_permission" "$screen_permission"
        if [[ -n "$screen_preview_json" ]]; then
            printf 'screen-preview --check:\n%s\n' "$screen_preview_json"
        fi
    else
        printf 'CLI binary:        not found (build with LUTTY_NATIVE_DEBUG=1 Scripts/build.sh all)\n'
    fi

    printf '\n--- Screen Recording TCC Notes ---\n'
    if [[ $codesign_adhoc -eq 1 ]]; then
        printf '* WARNING: Bundle uses ad-hoc / cdhash-pinned signing.\n'
        printf '  Every rebuild changes the cdhash, which can make macOS TCC silently reject ScreenCaptureKit\n'
        printf '  even if Lutty still looks ticked in System Settings.\n'
        printf '  For persistent grants across builds, sign with a stable certificate:\n'
        printf '    LUTTY_CODESIGN_IDENTITY="Developer ID Application: <Name>" Scripts/build-app.sh\n'
    elif [[ $bundle_exists -eq 1 && "$signing_stability" == "stable-identity" ]]; then
        printf '* Stable signing identity detected (%s); Screen Recording TCC grants persist across rebuilds.\n' "$authority_summary"
    fi
    printf '* If Screen Recording is denied or was just granted mid-session:\n'
    printf '    1. Reset stale TCC entry (if stuck): tccutil reset ScreenCapture %s\n' "$bundle_id"
    printf '    2. Open System Settings:             open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"\n'
    printf '    3. Enable Lutty and RELAUNCH Lutty.app (macOS requires process restart for new TCC grants).\n'
    printf '    4. Alternatively, use Record > Screen > Choose Screen... (SCContentSharingPicker per-session consent).\n'
    printf '\n--- Manual Live Preview & Cmd-Tab Continuity Checklist (Plan 89) ---\n'
    printf '  [ ] Launch Lutty.app -> Record -> Capture; confirm Camera, Microphone, Screen status chips.\n'
    printf '  [ ] Select Display, Single Window, Application, and Choose Screen... -> live frames appear < 1s.\n'
    printf '  [ ] Press Cmd+Tab to another app while Lutty window remains visible -> camera & screen stay live.\n'
    printf '  [ ] Minimize Lutty window -> preview pauses cleanly; restore -> preview resumes.\n'
    printf '  [ ] Record a 5s take and verify camera.mov + screen.mov via `lutty-cli record session show <take>`.\n'
fi

if [[ $strict_mode -eq 1 ]]; then
    if [[ $bundle_exists -ne 1 ]]; then
        exit 1
    fi
    if [[ $codesign_valid -ne 1 || $codesign_adhoc -eq 1 ]]; then
        exit 1
    fi
    if [[ "$screen_permission" != "authorized" ]]; then
        exit 1
    fi
fi
