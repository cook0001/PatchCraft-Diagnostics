#!/bin/zsh
# SPDX-License-Identifier: BSD-3-Clause AND BSD-4-Clause
# Collect-PatchCraft-Diagnostics.command
# Standalone read-only diagnostic and log collector for macOS patcher troubleshooting
# (BridgePatcher, OpenCore Legacy Patcher, Golden Gate, OCPBP, and Intel T2 Macs).
# Zero Python or Xcode Command Line Tools required; runs on macOS 10.13+ and RecoveryOS.
#
# Copyright (c) 2026 Daniel Cook (cook0001). Licensed under BSD 3-Clause (see LICENSE).
# Portions adapted from bridgepatcher/BridgePatcher PR #956
# (Copyright (c) 2026 Albert Steinhof and BridgePatcher contributors) under BSD 4-Clause;
# see THIRD-PARTY-NOTICES.txt for full copyright notice, conditions, and disclaimer.

emulate -L zsh
setopt NULL_GLOB

SCRIPT_VERSION="1.3.5"
SCRIPT_PATH="${0:A}"
SCRIPT_DIR="${SCRIPT_PATH:h}"

# Mirrors bridgepatcher/constants.py and bridgepatcher/support/{global_settings,logging_handler}.py
PATCHER_NVRAM_GUID="4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102"
PATCHER_NVRAM_PREFIX="BridgePatcher-"
LEGACY_NVRAM_PREFIX="OCLP-"  # branding: legacy - NVRAM prefix of legacy installs
ROOT_PATCH_MANIFEST="/System/Library/CoreServices/BridgePatcher.plist"
ROOT_PATCH_MANIFEST_VERSION_KEY="BridgePatcher"
LEGACY_ROOT_PATCH_MANIFEST="/System/Library/CoreServices/OpenCore-Legacy-Patcher.plist"
LEGACY_ROOT_PATCH_MANIFEST_VERSION_KEY="OpenCore Legacy Patcher"  # branding: keep - manifest key of legacy installs
SETTINGS_PLIST="/Users/Shared/.com.bridgepatcher.bridgepatcher.plist"
LEGACY_SETTINGS_PLIST="/Users/Shared/.com.dortania.opencore-legacy-patcher.plist"
APP_INSTALL_DIRECTORY="/Library/Application Support/albert-mueller/BridgePatcher"
LEGACY_APP_INSTALL_DIRECTORY="/Library/Application Support/albert-mueller/OpenCore-Patcher-T2"
LEGACY_DORTANIA_INSTALL_DIRECTORY="/Library/Application Support/Dortania"
METALLIB_INSTALL_PATH="/Library/Application Support/Pyquick/MetallibSupportPkg"

OUT_DIR=""
TARGET_VOL=""
typeset -a EXTRA_EFIS
typeset -a ATTACH_FILES
ISSUE_STAGE=""
ISSUE_NOTE=""
SCREENSHOT_MODE="ask"
SUDO_MODE="ask"
LOG_WINDOW="3h"
INCLUDE_UNIFIED_LOG=1
INCLUDE_SYSDIAGNOSE=0
NON_INTERACTIVE=0
REVEAL_OUTPUT=1
FORCE_TERMINAL=0
SPLIT_MB=24
UNIFIED_LOG_CHUNK_MB=128
OFFLINE_DIAG_MAX_BYTES=$(( 48 * 1024 * 1024 ))
REDACT_IDENTIFIERS=0
OPENCORE_LOGS_ONLY_DIR=""
OPENCORE_LOGS_OWNER=""
OWNER_UID_GID=""
PROGRESS_LOG=""
UPLOAD_ENABLED=0
UPLOAD_FILE=""
UPLOAD_URL=""
UPLOAD_REPO=""
UPLOAD_ISSUE=""
UPLOAD_CODE=""
UPLOAD_ENDPOINT="${PATCHCRAFT_UPLOAD_ENDPOINT:-https://logs.patchcraft.dev}"
UPLOAD_KEY_ID="${PATCHCRAFT_UPLOAD_KEY_ID:-pc-log-2026-01}"
UPLOAD_PUBKEY_PATH="${PATCHCRAFT_UPLOAD_PUBKEY:-}"
UPLOAD_MAX_BYTES=262144000
UPLOAD_CHUNK_BYTES=16777216
HEALTH_AUDIT_MODE=0
HEALTH_WINDOW="24h"
HEALTH_OUT=""
UPLOAD_HEALTH=0
HEALTH_SCHEDULE_ACTION=""
HEALTH_AUDIT_CONTENT_TYPE="application/vnd.patchcraft.health-audit+json"
HEALTH_AUDIT_MAX_BYTES=262144
HEALTH_SCHEDULE_LABEL="dev.patchcraft.diagnostics.health"
UPLOAD_EMBEDDED_PUBKEY='
-----BEGIN PUBLIC KEY-----
MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAq8kUzlmN5OYgVq1Dlls5
6nX4CiRm0iMOhBhPZKDuHFl57mHsNNnoz22A7+Bo8GjW0mDZno5qamB2tI7NDkdK
YBJ4p0V+F558RBvWfqmRX6WJJjSEzT2SCp0MIY4yabIfYh6Zi7jecJauuJPTt305
yPPhcE/EYWzYBYsuQ4a4oMR+JmbmQNdYpMUfsZBGcECct027i46Ggm0XRwqT8cvN
GaAhYs/71nDASQo6y0dlFgS7p64MWlJzpKjRNaDlzeeTwzfD3U9cxn3W97bqE0ZQ
s1N3U3ffMH/NvB4ozJw2Oc70HkapeHtUZpId637BHUGh6K6BBIQuGdXc7n5e4BAc
cMXXy6+DRBusZhnqyPMt9H4b65I5ucDcvA9U1AbrLTU96FhN6rwWFrovlYTkZjAd
gK4hL9W7A9XTsJUkbOF9mmm/BVtHpyoOLZZ9JUzpw0isyLcQWV0a2jqUMck8K1W+
cHNhbEWO3kCPvpydUUIaHxBqtznheCddpJSttMAwDqhHAgMBAAE=
-----END PUBLIC KEY-----
'
INSTALLER_STAGE_DATA_FOUND=0
INSTALLER_LOG_COUNT=0
INSTALLER_USB_COUNT=0
RESOLVED_SYS_ROOT=""
RESOLVED_DATA_ROOT=""
RESOLVED_VOL_GROUP=""
RESOLVED_CONTAINER=""
RESOLVED_BUS_PROTOCOL=""
RESOLVED_DEVICE_LOC=""
RESOLVED_MEDIA_NAME=""

IS_RECOVERY=0
HAS_GUI=0
USE_DIALOGS=0
ELEVATED=0
ELEVATION_METHOD="none"
SCREENSHOT_COUNT=0
ATTACHED_COUNT=0
EFI_COUNT=0
OC_LOG_COUNT=0
PANIC_COUNT=0
APP_LOG_COUNT=0
VAR_LOG_COUNT=0
OFFLINE_CAPTURED=0
T2_PANIC_TOTAL=0
T2_PANIC_SEP=0
T2_BRIDGE_FIRMWARE="unknown"
T2_LATEST_PANIC=""
FIND_MY_STATUS="unknown"
ACTIVATION_LOCK_STATUS="unknown"
OFFLINE_MACOS=""
OFFLINE_DRIVE=""
OFFLINE_ENCRYPTION=""
OFFLINE_VERIFY=""
OFFLINE_DIAG_FILES=0
OFFLINE_DIAG_BYTES=0
OFFLINE_DIAG_STATUS="none"
SPLIT_MODE=0
typeset -a OUTPUT_ARCHIVES
typeset -a SECTION_STATUSES
typeset -a WARNINGS

WORK_DIR=""
STAGE_DIR=""
BUNDLE_NAME=""
LOG_FILE=""
_PRIV_DIR=""
_PRIV_CALLER_UID=""
_PRIV_CALLER_GID=""
_PRIV_MNT_ROOT=""
typeset -a _PRIV_TEMP_MOUNTS
_PRIV_CLEANUP_DONE=0
_OCLOGS_MNT_ROOT=""
typeset -a _OCLOGS_TEMP_MOUNTS
_OCLOGS_CLEANUP_DONE=0
_HEALTH_WORK_TMP=""
_HEALTH_CLEANUP_DONE=0
_UPLOAD_WORK_TMP=""
_MAIN_CLEANUP_DONE=0
REAL_USER="${SUDO_USER:-${USER:-$(/usr/bin/id -un 2>/dev/null || echo "")}}"
if [[ -z "$REAL_USER" || "$REAL_USER" == "root" ]]; then
    _console_user="$(/usr/bin/stat -f %Su /dev/console 2>/dev/null || echo "")"
    if [[ -n "$_console_user" && "$_console_user" != "root" && "$_console_user" != "loginwindow" && "$_console_user" != "_mbsetupuser" ]]; then
        REAL_USER="$_console_user"
    fi
fi
REAL_HOME="$HOME"
if [[ -n "$REAL_USER" && "$REAL_USER" != "root" && ( -n "${SUDO_USER:-}" || "$REAL_HOME" == "/var/root" || "$REAL_HOME" == "/" ) ]]; then
    _sudo_home="$(/usr/bin/dscl . -read "/Users/$REAL_USER" NFSHomeDirectory 2>/dev/null | LC_ALL=C /usr/bin/awk '{print $2}')"
    [[ -n "$_sudo_home" && -d "$_sudo_home" ]] && REAL_HOME="$_sudo_home"
fi

resolve_real_full_name() {
    REAL_FULL_NAME=""
    if [[ -n "$REAL_USER" && "$REAL_USER" != "root" && "$REAL_USER" != "Shared" ]]; then
        REAL_FULL_NAME="$(/usr/bin/dscl . -read "/Users/$REAL_USER" RealName 2>/dev/null | LC_ALL=C /usr/bin/awk '
            /^RealName:[[:space:]]*$/ { if (getline > 0) { sub(/^[[:space:]]+/, ""); print }; exit }
            /^RealName:[[:space:]]+/ { sub(/^RealName:[[:space:]]+/, ""); print; exit }
        ' || echo "")"
    fi
}

LOCAL_HOST="$(/usr/sbin/scutil --get LocalHostName 2>/dev/null || echo "")"
COMPUTER_NAME="$(/usr/sbin/scutil --get ComputerName 2>/dev/null || echo "")"
HOST_NAME="$(/usr/sbin/scutil --get HostName 2>/dev/null || echo "")"
FQDN_HOST="$(/bin/hostname -f 2>/dev/null || /bin/hostname 2>/dev/null || echo "")"
if [[ -z "$HOST_NAME" ]]; then
    HOST_NAME="$FQDN_HOST"
fi
SHORT_HOST="$(/bin/hostname -s 2>/dev/null || echo "")"
if [[ -z "$SHORT_HOST" ]]; then
    SHORT_HOST="${HOST_NAME%%.*}"
fi
_platform_ioreg="$(/usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null || echo "")"
HOST_HW_UUID="$(print -r -- "$_platform_ioreg" | LC_ALL=C /usr/bin/awk -F'"' '/"IOPlatformUUID"/ {print $4; exit}' || echo "")"
HOST_SERIAL="$(print -r -- "$_platform_ioreg" | LC_ALL=C /usr/bin/awk -F'"' '/"IOPlatformSerialNumber"/ {print $4; exit}' || echo "")"
unset _platform_ioreg _console_user _sudo_home
resolve_real_full_name

usage() {
    cat <<'EOF'
Usage: Collect-PatchCraft-Diagnostics.command [options]

Collects hardware specs, IORegistry dumps, patcher state/logs (BridgePatcher, OCLP,
Golden Gate, OCPBP), sanitized EFI configs, Stage 1/2 installer diagnostics, kernel panics,
crash reports, /var/log, macOS Unified Logs, and optional screenshots into a zip archive.

Options:
  --out DIR                 Output directory (default: ~/Desktop or current dir)
  --target PATH             Mount point of the macOS install that had the panic,
                            if it isn't the one running (skips the question)
  --efi PATH                Additional mounted EFI volume to capture (repeatable)
  --attach PATH             Attach an existing screenshot or photo (repeatable)
  --stage TEXT              Issue stage label (skips interactive stage prompt)
  --note TEXT               Short description of the issue (skips note prompt)
  --screenshot-mode MODE    ask (default), full, interactive, or none
  --no-screenshots          Shorthand for --screenshot-mode none
  --sudo                    Request admin privileges without asking first
  --no-sudo                 Skip admin elevation (read-only unprivileged capture)
  --log-window WINDOW       Full unfiltered unified log window: 3h (default), 1h, 6h, or boot
  --no-unified-log          Skip unified log capture
  --sysdiagnose             Also capture Apple sysdiagnose (slow, large, unredacted)
  --split-mb N              Split output zip if larger than N MB (default: 24; 0 disables)
  --no-split                Always keep everything in a single .zip file
  --redact-identifiers      Also redact hardware serials, MLB, UUID, ROM, and ApECID
                            (for sharing on public GitHub issues)
  --options-file PATH       Read collector options from a KEY=VALUE file (used by GUI)
  --opencore-logs-only DIR  Copy opencore-*.txt / Lilu_*.txt from EFI partitions to DIR
                            and exit
  --non-interactive, --yes  Disable interactive prompts and use flags/defaults
  --no-reveal               Do not reveal output archive in Finder
  --terminal                Use Terminal prompts instead of native macOS dialogs
  --upload                  Encrypt (.pcenc v1) and upload the collected single-archive
                            .zip privately (forces --no-split; macOS 11+ LibreSSL CLI)
  --upload-file PATH        Skip collection and encrypt+upload an existing .zip bundle
  --upload-url URL          Target GitHub Issue/PR URL (or owner/repo#number)
  --upload-repo OWNER/REPO  Target GitHub repository slug (use with --upload-issue)
  --upload-issue N          Target GitHub Issue or PR number
  --upload-code CODE        Maintainer-issued one-time upload code (skips GitHub login)
  --upload-endpoint URL     Override upload server endpoint (HTTPS or localhost/127.0.0.1)
  --upload-pubkey PATH      Override recipient RSA SPKI public key PEM path
  --upload-key-id ID        Override recipient key_id (default: pc-log-2026-01)
  --health-audit            Run a fast, unprivileged local health audit producing a small,
                            strictly structured, PII-free JSON summary (no raw logs)
  --health-window WINDOW    Unified log window for --health-audit: 1h, 6h, 24h (default), 7d
  --health-out PATH         Write health audit JSON to exact path (or '-' for stdout)
  --upload-health           Encrypt (.pcenc v1) and submit the health audit JSON via GitHub
                            Device Flow to the volunteer health_audit lane
  --install-weekly-schedule Install an opt-in user LaunchAgent (Sundays 10:00, local only)
  --uninstall-weekly-schedule
                            Remove the weekly local health-audit LaunchAgent
  --schedule-status         Print whether the weekly local health-audit LaunchAgent is installed
  -h, --help                Show this help and exit
EOF
}

log_msg() {
    local ts
    ts="$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)"
    print -r -- "$1"
    if [[ -n "$LOG_FILE" ]]; then
        print -r -- "[$ts] $1" >> "$LOG_FILE"
    fi
    if [[ -n "$PROGRESS_LOG" ]]; then
        print -r -- "$1" >> "$PROGRESS_LOG" 2>/dev/null || true
    fi
}

log_warn() {
    WARNINGS+=("$1")
    log_msg "WARN: $1"
}

record_section() {
    local sec_name="$1"
    local sec_status="$2"
    local sec_detail="$3"
    SECTION_STATUSES+=("${sec_name}|${sec_status}|${sec_detail}")
}

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/}"
    s="${s//$'\t'/\\t}"
    print -rn -- "$s"
}

nvram_get_clean() {
    local key="$1"
    local raw val
    raw="$(/usr/sbin/nvram "$key" 2>/dev/null)" || return 1
    [[ -z "$raw" ]] && return 1
    val="${raw#*$'\t'}"
    val="${val%%\%00*}"
    val="${val//$'\r'/}"
    print -r -- "$val"
}

# BridgePatcher NVRAM variable (ie. "Version" -> BridgePatcher-Version), falling back to the
# key legacy installs wrote before the rename
patcher_nvram_get() {
    nvram_get_clean "${PATCHER_NVRAM_GUID}:${PATCHER_NVRAM_PREFIX}$1" ||
        nvram_get_clean "${PATCHER_NVRAM_GUID}:${LEGACY_NVRAM_PREFIX}$1"
}

# Prints the root patch manifest of a system root ("" for the booted system) and the key
# holding the patcher version in it, separated by a tab. The manifest of legacy installs
# is used when BridgePatcher's own one isn't present.
root_patch_manifest_of() {
    local sys_root="$1"
    if [[ -f "${sys_root}${ROOT_PATCH_MANIFEST}" ]]; then
        print -r -- "${sys_root}${ROOT_PATCH_MANIFEST}"$'\t'"${ROOT_PATCH_MANIFEST_VERSION_KEY}"
    elif [[ -f "${sys_root}${LEGACY_ROOT_PATCH_MANIFEST}" ]]; then
        print -r -- "${sys_root}${LEGACY_ROOT_PATCH_MANIFEST}"$'\t'"${LEGACY_ROOT_PATCH_MANIFEST_VERSION_KEY}"
    else
        return 1
    fi
}

plist_read_key() {
    local plist_path="$1"
    local key_path="$2"
    [[ -f "$plist_path" ]] || return 1
    local escaped_key="${key_path// /\\ }"
    /usr/libexec/PlistBuddy -c "Print :${escaped_key}" "$plist_path" 2>/dev/null
}

# Single-pass BSD awk redactor compatible with macOS 10.13-26 (avoids {m,n} interval quantifiers).
# Preserves /Users/Shared while scrubbing real home directories and personal identifiers.
sanitize_text() {
    LC_ALL=C \
        PCD_RUSER="$REAL_USER" \
        PCD_RNAME="$REAL_FULL_NAME" \
        PCD_LHOST="$LOCAL_HOST" \
        PCD_HNAME="$HOST_NAME" \
        PCD_FQDN="$FQDN_HOST" \
        PCD_SHOST="$SHORT_HOST" \
        PCD_CNAME="$COMPUTER_NAME" \
        PCD_HW_UUID="$HOST_HW_UUID" \
        PCD_HW_SERIAL="$HOST_SERIAL" \
        PCD_REDACT_IDS="$REDACT_IDENTIFIERS" \
        /usr/bin/awk '
    function replace_fixed_ci(s, low_n, repl,    out, low_s, pos, nlen) {
        nlen = length(low_n)
        if (nlen == 0) return s
        low_s = tolower(s)
        if (index(low_s, low_n) == 0) return s
        out = ""
        while ((pos = index(low_s, low_n)) > 0) {
            out = out substr(s, 1, pos - 1) repl
            s = substr(s, pos + nlen)
            low_s = substr(low_s, pos + nlen)
        }
        return out s
    }
    function is_ident_char(ch) {
        return (ch != "" && ch ~ /^[A-Za-z0-9_-]$/)
    }
    function replace_token_ci(s, low_n, repl,    out, low_s, pos, nlen, prev_c, next_c) {
        nlen = length(low_n)
        if (nlen == 0) return s
        low_s = tolower(s)
        if (index(low_s, low_n) == 0) return s
        out = ""
        while ((pos = index(low_s, low_n)) > 0) {
            prev_c = (pos > 1) ? substr(s, pos - 1, 1) : ((length(out) > 0) ? substr(out, length(out), 1) : "")
            next_c = (pos + nlen <= length(s)) ? substr(s, pos + nlen, 1) : ""
            if (!is_ident_char(prev_c) && !is_ident_char(next_c)) {
                out = out substr(s, 1, pos - 1) repl
            } else {
                out = out substr(s, 1, pos + nlen - 1)
            }
            s = substr(s, pos + nlen)
            low_s = substr(low_s, pos + nlen)
        }
        return out s
    }
    function is_generic_host(h) {
        return (length(h) < 4 || h == "localhost" || h == "localhost.localdomain" || h == "macbook" || h == "macbook-pro" || h == "macbook-air" || h == "imac" || h == "macmini" || h == "mac-mini" || h == "macpro" || h == "mac-pro")
    }
    function is_generic_user(u) {
        return (length(u) < 3 || u == "root" || u == "shared" || u == "user" || u == "admin" || u == "guest" || u == "system" || u == "apple" || u == "daemon" || u == "nobody" || u == "staff" || u == "wheel" || u == "local" || u == "macos" || u == "test" || u == "default" || u == "mobile" || u == "kernel" || u == "window" || u == "metal" || u == "driver" || u == "server" || u == "client" || u == "helper" || u == "agent" || u == "config" || u == "debug" || u == "error" || u == "login" || u == "update" || u == "install" || u == "boot" || u == "disk" || u == "volume" || u == "audio" || u == "video" || u == "network" || u == "wifi" || u == "screen" || u == "display" || u == "memory" || u == "power" || u == "sleep")
    }
    function redact_users_with_prefix(s, pat, prefix,    out, m, uname) {
        out = ""
        while (match(s, pat)) {
            out = out substr(s, 1, RSTART - 1)
            m = substr(s, RSTART, RLENGTH)
            uname = substr(m, length(prefix) + 1)
            if (uname == "Shared" || uname == "[REDACTED]" || uname == "Deleted") {
                out = out m
            } else {
                out = out prefix "[REDACTED]"
            }
            s = substr(s, RSTART + RLENGTH)
        }
        return out s
    }
    function redact_users(s) {
        if (index(s, "\\134/Users\\134/") > 0) {
            s = redact_users_with_prefix(s, users_octal_re, "\\134/Users\\134/")
        }
        if (index(s, "\\/Users\\/") > 0) {
            s = redact_users_with_prefix(s, users_json_re, "\\/Users\\/")
        }
        if (index(s, "/Users/") > 0) {
            s = redact_users_with_prefix(s, users_plain_re, "/Users/")
        }
        return s
    }
    function leading_spaces(s) {
        match(s, /^[ ]*/)
        return RLENGTH
    }
    BEGIN {
        ruser = ENVIRON["PCD_RUSER"]
        rname = ENVIRON["PCD_RNAME"]
        lhost = ENVIRON["PCD_LHOST"]
        hname = ENVIRON["PCD_HNAME"]
        fqdn = ENVIRON["PCD_FQDN"]
        shost = ENVIRON["PCD_SHOST"]
        cname = ENVIRON["PCD_CNAME"]
        hw_uuid = ENVIRON["PCD_HW_UUID"]
        hw_serial = ENVIRON["PCD_HW_SERIAL"]
        redact_ids = ENVIRON["PCD_REDACT_IDS"] + 0

        in_wifi_block = 0
        wifi_indent = 0
        hex2 = "[0-9A-Fa-f][0-9A-Fa-f]"
        mac_re = hex2 ":" hex2 ":" hex2 ":" hex2 ":" hex2 ":" hex2
        mac_dash_re = hex2 "-" hex2 "-" hex2 "-" hex2 "-" hex2 "-" hex2
        email_re = "[A-Za-z0-9._%+-]+@[A-Za-z0-9][A-Za-z0-9-]*\\.[A-Za-z0-9.-]*[A-Za-z][A-Za-z]"
        users_seg_re = "[^]/[:space:]\047\"`,;<>()\\\\}]+"
        users_octal_re = "\\\\134/Users\\\\134/" users_seg_re
        users_json_re = "\\\\/Users\\\\/" users_seg_re
        users_plain_re = "/Users/" users_seg_re

        low_lhost = tolower(lhost)
        low_lhost_local = (low_lhost != "" ? low_lhost ".local" : "")
        low_hname = tolower(hname)
        low_fqdn = tolower(fqdn)
        low_shost = tolower(shost)
        low_hname_short = low_hname
        sub(/\..*$/, "", low_hname_short)
        low_cname = tolower(cname)
        low_cname_ascii = low_cname
        gsub(/\342\200\231/, "\047", low_cname_ascii)
        low_rname = tolower(rname)
        low_ruser = tolower(ruser)
        low_hw_uuid = tolower(hw_uuid)
        low_hw_serial = tolower(hw_serial)

        scrub_lhost = !is_generic_host(low_lhost)
        scrub_fqdn = (!is_generic_host(low_fqdn) && low_fqdn != low_lhost_local)
        scrub_hname = (!is_generic_host(low_hname) && low_hname != low_fqdn && low_hname != low_lhost_local)
        scrub_shost = (!is_generic_host(low_shost) && low_shost != low_lhost)
        scrub_hname_short = (!is_generic_host(low_hname_short) && low_hname_short != low_lhost && low_hname_short != low_shost)
        scrub_cname = (!is_generic_host(low_cname) && low_cname != low_lhost && low_cname != low_hname && low_cname != low_fqdn)
        scrub_cname_ascii = (low_cname_ascii != low_cname && !is_generic_host(low_cname_ascii) && low_cname_ascii != low_lhost && low_cname_ascii != low_hname && low_cname_ascii != low_fqdn)
        scrub_rname = (length(low_rname) >= 4 && low_rname != "root" && low_rname != "shared" && low_rname != "system administrator" && low_rname != low_ruser)
        scrub_ruser_strict = (length(ruser) >= 3 && ruser != "root" && ruser != "Shared")
        scrub_ruser_token = !is_generic_user(low_ruser)
        scrub_hw_uuid = (redact_ids == 1 && length(low_hw_uuid) >= 32)
        scrub_hw_serial = (redact_ids == 1 && length(low_hw_serial) >= 8)
    }
    {
        line = $0

        # System Profiler Wi-Fi SSID blocks (Current Network Information / Other Local Wi-Fi Networks)
        if (line ~ /^[ ]*(Current Network Information|Other Local Wi-Fi Networks):[[:space:]]*$/) {
            in_wifi_block = 1
            wifi_indent = leading_spaces(line)
            print line
            next
        }
        if (in_wifi_block) {
            sp = leading_spaces(line)
            if (line ~ /^[[:space:]]*$/ || sp <= wifi_indent) {
                in_wifi_block = 0
            } else if (sp > wifi_indent && line ~ /:[[:space:]]*$/) {
                if (line !~ /^[ ]+(PHY Mode|Channel|Country Code|Network Type|Security|Signal \/ Noise|Transmit Rate|MCS Index|BSSID|Status|Supported Channels|Wake On Wireless|AirDrop|Auto Unlock|Current Network Information|Other Local Wi-Fi Networks):/) {
                    sub(/[^[:space:]].*:$/, "[REDACTED_SSID]:", line)
                }
            }
        }

        # Hardware identifiers are kept by default for T2 research, unless --redact-identifiers
        # is passed for public GitHub issue sharing.
        if (redact_ids == 1) {
            if (index(line, "Serial") > 0 || index(line, "serial") > 0) {
                gsub(/Serial Number \(system\):.*/, "Serial Number (system): [REDACTED]", line)
                gsub(/Serial Number \(processor tray\):.*/, "Serial Number (processor tray): [REDACTED]", line)
                gsub(/Serial Number:[[:space:]]*.*/, "Serial Number: [REDACTED]", line)
                gsub(/"IOPlatformSerialNumber"[[:space:]]*=[[:space:]]*[^,;)}]+/, "\"IOPlatformSerialNumber\" = \"[REDACTED]\"", line)
                gsub(/"serial-number"[[:space:]]*=[[:space:]]*<[^>]+>/, "\"serial-number\" = <[REDACTED]>", line)
                gsub(/"kUSBSerialNumberString"[[:space:]]*=[[:space:]]*"[^"]*"/, "\"kUSBSerialNumberString\" = \"[REDACTED]\"", line)
                gsub(/"USB Serial Number"[[:space:]]*=[[:space:]]*"[^"]*"/, "\"USB Serial Number\" = \"[REDACTED]\"", line)
            }
            if (index(line, "UUID") > 0 || index(line, "uuid") > 0 || index(line, "UDID") > 0 || index(line, "system-id") > 0) {
                gsub(/Hardware UUID:.*/, "Hardware UUID: [REDACTED]", line)
                gsub(/Provisioning UDID:.*/, "Provisioning UDID: [REDACTED]", line)
                gsub(/Platform UUID:.*/, "Platform UUID: [REDACTED]", line)
                gsub(/kern\.uuid[[:space:]:=]+.*/, "kern.uuid: [REDACTED]", line)
                gsub(/"IOPlatformUUID"[[:space:]]*=[[:space:]]*[^,;)}]+/, "\"IOPlatformUUID\" = \"[REDACTED]\"", line)
                gsub(/"system-id"[[:space:]]*=[[:space:]]*<[^>]+>/, "\"system-id\" = <[REDACTED]>", line)
                gsub(/"platform-uuid"[[:space:]]*=[[:space:]]*<[^>]+>/, "\"platform-uuid\" = <[REDACTED]>", line)
                gsub(/"hardware-uuid"[[:space:]]*=[[:space:]]*<[^>]+>/, "\"hardware-uuid\" = <[REDACTED]>", line)
                gsub(/"HardwareUUID"[[:space:]]*[:=][[:space:]]*"[^"]*"/, "\"HardwareUUID\": \"[REDACTED]\"", line)
                gsub(/"PlatformUUID"[[:space:]]*[:=][[:space:]]*"[^"]*"/, "\"PlatformUUID\": \"[REDACTED]\"", line)
                gsub(/\047uuid_sha1\047:[[:space:]]*\047[^\047]*\047/, "\047uuid_sha1\047: \047[REDACTED]\047", line)
                if (index(line, "previous-system-uuid") > 0 && match(line, /("?previous-system-uuid"?)[[:space:]:=]+/)) {
                    line = substr(line, 1, RSTART + RLENGTH - 1) "[REDACTED]"
                }
            }
            if (index(line, "OCLP-Spoofed") > 0 || index(line, "BridgePatcher-Spoofed") > 0 || index(line, "SerialNumber") > 0) { # branding: legacy
                if (match(line, /(OCLP-Spoofed-SN|OCLP-Spoofed-MLB|BridgePatcher-Spoofed-SN|BridgePatcher-Spoofed-MLB|SystemSerialNumber|BoardSerialNumber)/)) { # branding: legacy
                    line = substr(line, 1, RSTART + RLENGTH - 1) " [REDACTED]"
                }
            }
            if (index(line, "MLB") > 0 || index(line, "ROM") > 0 || index(line, "SystemUUID") > 0 || index(line, "SystemID") > 0 || index(line, "SerialNumber") > 0) {
                if (line ~ /"(MLB|ROM|SystemUUID|SystemID|SystemSerialNumber|BoardSerialNumber)"[[:space:]]*=/) {
                    if (match(line, /"(MLB|ROM|SystemUUID|SystemID)"[[:space:]]*=[[:space:]]*<[^>]+>/)) {
                        key_tok = substr(line, RSTART, index(substr(line, RSTART), "=") - 1)
                        line = substr(line, 1, RSTART - 1) key_tok "= <[REDACTED]>" substr(line, RSTART + RLENGTH)
                    }
                    if (match(line, /"(MLB|ROM|SystemUUID|SystemID|SystemSerialNumber|BoardSerialNumber)"[[:space:]]*=[[:space:]]*"[^"]*"/)) {
                        key_tok = substr(line, RSTART, index(substr(line, RSTART), "=") - 1)
                        line = substr(line, 1, RSTART - 1) key_tok "= \"[REDACTED]\"" substr(line, RSTART + RLENGTH)
                    }
                }
                if (line ~ /(^|[[:space:]])(MLB|ROM|SystemUUID|SystemID)[[:space:]]*[:=]/) {
                    if (match(line, /(MLB|ROM|SystemUUID|SystemID)[[:space:]]*[:=]/)) {
                        line = substr(line, 1, RSTART + RLENGTH - 1) " [REDACTED]"
                    }
                }
            }
            if (index(line, "[REDACTED]") == 0 && (index(line, "ApECID") > 0 || index(line, "ap-ecid") > 0 || index(line, "random-seed") > 0)) {
                if (match(line, /(ApECID|"ap-ecid"|"random-seed")[[:space:]:=]+/)) {
                    line = substr(line, 1, RSTART + RLENGTH - 1) "[REDACTED]"
                }
            }
        }

        if (index(line, "Name:") > 0 || index(line, "Network") > 0) {
            gsub(/Computer Name:[[:space:]]*.*/, "Computer Name: [REDACTED]", line)
            gsub(/User Name:[[:space:]]*.*/, "User Name: [REDACTED]", line)
            gsub(/Network Signature:[[:space:]]*.*/, "Network Signature: [REDACTED]", line)
            gsub(/NetworkSignatureHash:[[:space:]]*.*/, "NetworkSignatureHash: [REDACTED]", line)
        }
        if (index(line, "MAC") > 0 || index(line, "Address:") > 0) {
            gsub(/"IOMACAddress"[[:space:]]*=[[:space:]]*<[^>]+>/, "\"IOMACAddress\" = <[REDACTED]>", line)
            gsub(/MAC Address:.*/, "MAC Address: [REDACTED]", line)
            gsub("Address: " mac_dash_re, "Address: [REDACTED_MAC]", line)
        }

        # Find My / iCloud / Bluetooth NVRAM tokens. The spoofed serial NVRAM variables
        # (BridgePatcher-Spoofed-SN/MLB) are kept on purpose: T2 research depends on them.
        if (index(line, "fmm-") > 0 || index(line, "bluetooth") > 0 || index(line, "SerialNumber") > 0) {
            if (match(line, /(fmm-mobileme-token-[^[:space:]:=]+|fmm-computer-name|bluetoothActiveControllerInfo|bluetoothInternalControllerInfo)/)) {
                line = substr(line, 1, RSTART + RLENGTH - 1) " [REDACTED]"
            }
        }

        # Wi-Fi SSID / BSSID / Passphrase key-value patterns in logs
        # Preserve PCI Subsystem IDs (e.g. "PCIe Device: [6:0:0], DID=0x679e, RID=0x0, SSID=0x125").
        if (index(line, "SSID") > 0 || index(line, "Passphrase") > 0 || index(line, "passphrase") > 0 || index(line, "psk") > 0) {
            if (line ~ /(SSID|BSSID|Passphrase|passphrase|psk)[[:space:]]*[:=]/) {
                if (!(line ~ /(PCIe Device|DID=0x|VID=0x|RID=0x)/ && line !~ /BSSID/ && line ~ /SSID[[:space:]]*=[[:space:]]*0x[0-9A-Fa-f]+/)) {
                    gsub(/([Bb]?SSID)[[:space:]]*[:=][[:space:]]*[^],;)}]+/, "[REDACTED_WIFI]", line)
                }
                gsub(/([Pp]assphrase|psk)[[:space:]]*[:=][[:space:]]*[^],;)}]+/, "[REDACTED_SECRET]", line)
            }
        }
        if (index(line, "assword") > 0 || index(line, "uthKey") > 0 || index(line, "uthkey") > 0) {
            if (line ~ /([Pp]assword|[Aa]uth[Kk]ey)[[:space:]]*[:=]/) {
                gsub(/([Pp]assword|[Aa]uth[Kk]ey)[[:space:]]*[:=][[:space:]]*[^][:space:],;)}]+/, "[REDACTED_SECRET]", line)
            }
        }

        # 6-octet MAC addresses (does not collide with HH:MM:SS or PCI vendor:device)
        if (index(line, ":") > 0) {
            gsub(mac_re, "[REDACTED_MAC]", line)
        }

        # Email addresses (domain must contain a dot + alphabetic TLD, so ioreg @addr nodes stay intact)
        if (index(line, "@") > 0) {
            gsub(email_re, "[REDACTED_EMAIL]", line)
        }

        # Local /Users/<username> paths across literal, JSON-escaped, and Sandbox octal-escaped forms
        if (index(line, "Users") > 0) {
            line = redact_users(line)
        }

        # Unified-log user session messages (TargetUserSession / ConsoleUser)
        if (index(line, "TargetUserSession") > 0) {
            if (match(line, /TargetUserSession[[:space:]]+[0-9]+[[:space:]]+for[[:space:]]+[^][:space:],;)}]+/)) {
                seg = substr(line, RSTART, RLENGTH)
                tu_tok = seg
                sub(/^.*[[:space:]]/, "", tu_tok)
                if (tu_tok != "NULL" && tu_tok != "root" && tu_tok != "[REDACTED]") {
                    sub(/[^][:space:],;)}]+$/, "[REDACTED]", seg)
                    line = substr(line, 1, RSTART - 1) seg substr(line, RSTART + RLENGTH)
                }
            } else if (match(line, /TargetUserSession[[:space:]]+[^][:space:]0-9,;)}][^][:space:],;)}]*[[:space:]]+[0-9]+/)) {
                seg = substr(line, RSTART, RLENGTH)
                tu_tok = seg
                sub(/^TargetUserSession[[:space:]]+/, "", tu_tok)
                sub(/[[:space:]]+[0-9]+$/, "", tu_tok)
                if (tu_tok != "NULL" && tu_tok != "root" && tu_tok != "[REDACTED]") {
                    sub(/^TargetUserSession[[:space:]]+[^][:space:],;)}]+/, "TargetUserSession [REDACTED]", seg)
                    line = substr(line, 1, RSTART - 1) seg substr(line, RSTART + RLENGTH)
                }
            }
        }
        if (index(line, "ConsoleUser") > 0 && index(line, "\047") > 0) {
            cu_out = ""
            cu_rem = line
            while (match(cu_rem, /\047[^\047]+\047/)) {
                cu_out = cu_out substr(cu_rem, 1, RSTART - 1)
                cu_tok = substr(cu_rem, RSTART + 1, RLENGTH - 2)
                if (cu_tok == "NULL" || cu_tok == "root" || cu_tok == "loginwindow" || cu_tok == "_mbsetupuser" || cu_tok == "[REDACTED]") {
                    cu_out = cu_out "\047" cu_tok "\047"
                } else {
                    cu_out = cu_out "\047[REDACTED]\047"
                }
                cu_rem = substr(cu_rem, RSTART + RLENGTH)
            }
            line = cu_out cu_rem
        }

        # Hostnames, ComputerName, RealName, username, and (under --redact-identifiers) literal hardware UUID/serial
        low_line = tolower(line)
        if (scrub_lhost && index(low_line, low_lhost_local) > 0) {
            line = replace_fixed_ci(line, low_lhost_local, "[REDACTED_HOST].local")
            low_line = tolower(line)
        }
        if (scrub_fqdn && index(low_line, low_fqdn) > 0) {
            line = replace_fixed_ci(line, low_fqdn, "[REDACTED_HOST]")
            low_line = tolower(line)
        }
        if (scrub_hname && index(low_line, low_hname) > 0) {
            line = replace_fixed_ci(line, low_hname, "[REDACTED_HOST]")
            low_line = tolower(line)
        }
        if (scrub_cname && index(low_line, low_cname) > 0) {
            line = replace_fixed_ci(line, low_cname, "[REDACTED_HOST]")
            low_line = tolower(line)
        }
        if (scrub_cname_ascii && index(low_line, low_cname_ascii) > 0) {
            line = replace_fixed_ci(line, low_cname_ascii, "[REDACTED_HOST]")
            low_line = tolower(line)
        }
        if (scrub_lhost && index(low_line, low_lhost) > 0) {
            line = replace_token_ci(line, low_lhost, "[REDACTED_HOST]")
            low_line = tolower(line)
        }
        if (scrub_shost && index(low_line, low_shost) > 0) {
            line = replace_token_ci(line, low_shost, "[REDACTED_HOST]")
            low_line = tolower(line)
        }
        if (scrub_hname_short && index(low_line, low_hname_short) > 0) {
            line = replace_token_ci(line, low_hname_short, "[REDACTED_HOST]")
            low_line = tolower(line)
        }
        if (scrub_rname && index(low_line, low_rname) > 0) {
            line = replace_fixed_ci(line, low_rname, "[REDACTED]")
            low_line = tolower(line)
        }
        if (scrub_ruser_strict && index(low_line, low_ruser) > 0) {
            if (index(line, "kCFPreferences") > 0) {
                line = replace_fixed_ci(line, ", " low_ruser ", kcfpreferences", ", [REDACTED], kCFPreferences")
            }
            if (match(line, /^[-dlcbps][-rwxstST]+[@+]?[[:space:]]+[0-9]+[[:space:]]+/)) {
                rest = substr(line, RLENGTH + 1)
                if (tolower(substr(rest, 1, length(ruser))) == low_ruser && substr(rest, length(ruser) + 1, 1) ~ /[[:space:]]/) {
                    line = substr(line, 1, RLENGTH) "[REDACTED]" substr(rest, length(ruser) + 1)
                }
            }
            if (scrub_ruser_token) {
                line = replace_token_ci(line, low_ruser, "[REDACTED]")
            } else {
                line = replace_token_ci(line, "username: " low_ruser, "User: [REDACTED]")
                line = replace_token_ci(line, "username=" low_ruser, "User: [REDACTED]")
                line = replace_token_ci(line, "user: " low_ruser, "User: [REDACTED]")
                line = replace_token_ci(line, "user=" low_ruser, "User: [REDACTED]")
                line = replace_token_ci(line, "account: " low_ruser, "User: [REDACTED]")
                line = replace_token_ci(line, "account=" low_ruser, "User: [REDACTED]")
                line = replace_fixed_ci(line, "user=\"" low_ruser "\"", "user=\"[REDACTED]\"")
                line = replace_fixed_ci(line, "user=\047" low_ruser "\047", "user=\047[REDACTED]\047")
                line = replace_fixed_ci(line, "(" low_ruser ")", "([REDACTED])")
            }
            low_line = tolower(line)
        }
        if (scrub_hw_uuid && index(low_line, low_hw_uuid) > 0) {
            line = replace_fixed_ci(line, low_hw_uuid, "[REDACTED]")
            low_line = tolower(line)
        }
        if (scrub_hw_serial && index(low_line, low_hw_serial) > 0) {
            line = replace_fixed_ci(line, low_hw_serial, "[REDACTED]")
        }

        print line
    }'
}

sanitize_string() {
    print -r -- "$1" | sanitize_text
}

sanitize_filename() {
    emulate -L zsh
    setopt EXTENDED_GLOB
    local fname="$1"
    local h hl
    for h in "$FQDN_HOST" "$HOST_NAME" "$COMPUTER_NAME" "$LOCAL_HOST" "$SHORT_HOST"; do
        hl="${h:l}"
        if [[ ${#h} -ge 4 && "$hl" != "localhost" && "$hl" != "localhost.localdomain" && "$hl" != "macbook" && "$hl" != "macbook-pro" && "$hl" != "macbook-air" && "$hl" != "imac" && "$hl" != "macmini" && "$hl" != "mac-mini" && "$hl" != "macpro" && "$hl" != "mac-pro" ]]; then
            fname="${fname//(#i)${(b)h}/host}"
        fi
    done
    if [[ ${#REAL_FULL_NAME} -ge 4 && "${REAL_FULL_NAME:l}" != "root" && "${REAL_FULL_NAME:l}" != "shared" && "${REAL_FULL_NAME:l}" != "system administrator" ]]; then
        fname="${fname//(#i)${(b)REAL_FULL_NAME}/user}"
    fi
    if [[ ${#REAL_USER} -ge 3 && "${REAL_USER:l}" != "root" && "${REAL_USER:l}" != "shared" ]]; then
        fname="${fname//(#i)${(b)REAL_USER}/user}"
    fi
    if [[ $REDACT_IDENTIFIERS -eq 1 ]]; then
        if [[ ${#HOST_HW_UUID} -ge 32 ]]; then
            fname="${fname//(#i)${(b)HOST_HW_UUID}/uuid}"
        fi
        if [[ ${#HOST_SERIAL} -ge 8 ]]; then
            fname="${fname//(#i)${(b)HOST_SERIAL}/serial}"
        fi
    fi
    print -r -- "$fname"
}

# Stream-scrub sensitive keys in Apple XML plists (ioreg -a dumps) while preserving valid XML.
sanitize_plist_xml() {
    LC_ALL=C \
        PCD_RUSER="$REAL_USER" \
        PCD_RNAME="$REAL_FULL_NAME" \
        PCD_LHOST="$LOCAL_HOST" \
        PCD_HNAME="$HOST_NAME" \
        PCD_FQDN="$FQDN_HOST" \
        PCD_SHOST="$SHORT_HOST" \
        PCD_CNAME="$COMPUTER_NAME" \
        PCD_HW_UUID="$HOST_HW_UUID" \
        PCD_HW_SERIAL="$HOST_SERIAL" \
        PCD_REDACT_IDS="$REDACT_IDENTIFIERS" \
        /usr/bin/awk '
    function replace_fixed_ci(s, low_n, repl,    out, low_s, pos, nlen) {
        nlen = length(low_n)
        if (nlen == 0) return s
        low_s = tolower(s)
        if (index(low_s, low_n) == 0) return s
        out = ""
        while ((pos = index(low_s, low_n)) > 0) {
            out = out substr(s, 1, pos - 1) repl
            s = substr(s, pos + nlen)
            low_s = substr(low_s, pos + nlen)
        }
        return out s
    }
    function is_ident_char(ch) {
        return (ch != "" && ch ~ /^[A-Za-z0-9_-]$/)
    }
    function replace_token_ci(s, low_n, repl,    out, low_s, pos, nlen, prev_c, next_c) {
        nlen = length(low_n)
        if (nlen == 0) return s
        low_s = tolower(s)
        if (index(low_s, low_n) == 0) return s
        out = ""
        while ((pos = index(low_s, low_n)) > 0) {
            prev_c = (pos > 1) ? substr(s, pos - 1, 1) : ((length(out) > 0) ? substr(out, length(out), 1) : "")
            next_c = (pos + nlen <= length(s)) ? substr(s, pos + nlen, 1) : ""
            if (!is_ident_char(prev_c) && !is_ident_char(next_c)) {
                out = out substr(s, 1, pos - 1) repl
            } else {
                out = out substr(s, 1, pos + nlen - 1)
            }
            s = substr(s, pos + nlen)
            low_s = substr(low_s, pos + nlen)
        }
        return out s
    }
    function is_generic_host(h) {
        return (length(h) < 4 || h == "localhost" || h == "localhost.localdomain" || h == "macbook" || h == "macbook-pro" || h == "macbook-air" || h == "imac" || h == "macmini" || h == "mac-mini" || h == "macpro" || h == "mac-pro")
    }
    function is_generic_user(u) {
        return (length(u) < 3 || u == "root" || u == "shared" || u == "user" || u == "admin" || u == "guest" || u == "system" || u == "apple" || u == "daemon" || u == "nobody" || u == "staff" || u == "wheel" || u == "local" || u == "macos" || u == "test" || u == "default" || u == "mobile" || u == "kernel" || u == "window" || u == "metal" || u == "driver" || u == "server" || u == "client" || u == "helper" || u == "agent" || u == "config" || u == "debug" || u == "error" || u == "login" || u == "update" || u == "install" || u == "boot" || u == "disk" || u == "volume" || u == "audio" || u == "video" || u == "network" || u == "wifi" || u == "screen" || u == "display" || u == "memory" || u == "power" || u == "sleep")
    }
    function redact_users_with_prefix(s, pat, prefix,    out, m, uname) {
        out = ""
        while (match(s, pat)) {
            out = out substr(s, 1, RSTART - 1)
            m = substr(s, RSTART, RLENGTH)
            uname = substr(m, length(prefix) + 1)
            if (uname == "Shared" || uname == "[REDACTED]" || uname == "Deleted") {
                out = out m
            } else {
                out = out prefix "[REDACTED]"
            }
            s = substr(s, RSTART + RLENGTH)
        }
        return out s
    }
    function redact_users_in_str(s) {
        if (index(s, "\\134/Users\\134/") > 0) {
            s = redact_users_with_prefix(s, users_octal_re, "\\134/Users\\134/")
        }
        if (index(s, "\\/Users\\/") > 0) {
            s = redact_users_with_prefix(s, users_json_re, "\\/Users\\/")
        }
        if (index(s, "/Users/") > 0) {
            s = redact_users_with_prefix(s, users_plain_re, "/Users/")
        }
        return s
    }
    function scrub_string_value(val,    low_val) {
        if (index(val, ":") > 0) {
            gsub(mac_re, "[REDACTED_MAC]", val)
        }
        if (index(val, "@") > 0) {
            gsub(email_re, "[REDACTED_EMAIL]", val)
        }
        if (index(val, "Users") > 0) {
            val = redact_users_in_str(val)
        }
        low_val = tolower(val)
        if (scrub_lhost && index(low_val, low_lhost_local) > 0) {
            val = replace_fixed_ci(val, low_lhost_local, "[REDACTED_HOST].local")
            low_val = tolower(val)
        }
        if (scrub_fqdn && index(low_val, low_fqdn) > 0) {
            val = replace_fixed_ci(val, low_fqdn, "[REDACTED_HOST]")
            low_val = tolower(val)
        }
        if (scrub_hname && index(low_val, low_hname) > 0) {
            val = replace_fixed_ci(val, low_hname, "[REDACTED_HOST]")
            low_val = tolower(val)
        }
        if (scrub_cname && index(low_val, low_cname) > 0) {
            val = replace_fixed_ci(val, low_cname, "[REDACTED_HOST]")
            low_val = tolower(val)
        }
        if (scrub_cname_ascii && index(low_val, low_cname_ascii) > 0) {
            val = replace_fixed_ci(val, low_cname_ascii, "[REDACTED_HOST]")
            low_val = tolower(val)
        }
        if (scrub_lhost && index(low_val, low_lhost) > 0) {
            val = replace_token_ci(val, low_lhost, "[REDACTED_HOST]")
            low_val = tolower(val)
        }
        if (scrub_shost && index(low_val, low_shost) > 0) {
            val = replace_token_ci(val, low_shost, "[REDACTED_HOST]")
            low_val = tolower(val)
        }
        if (scrub_hname_short && index(low_val, low_hname_short) > 0) {
            val = replace_token_ci(val, low_hname_short, "[REDACTED_HOST]")
            low_val = tolower(val)
        }
        if (scrub_rname && index(low_val, low_rname) > 0) {
            val = replace_fixed_ci(val, low_rname, "[REDACTED]")
            low_val = tolower(val)
        }
        if (scrub_ruser_token && index(low_val, low_ruser) > 0) {
            val = replace_token_ci(val, low_ruser, "[REDACTED]")
            low_val = tolower(val)
        }
        if (scrub_hw_uuid && index(low_val, low_hw_uuid) > 0) {
            val = replace_fixed_ci(val, low_hw_uuid, "[REDACTED]")
            low_val = tolower(val)
        }
        if (scrub_hw_serial && index(low_val, low_hw_serial) > 0) {
            val = replace_fixed_ci(val, low_hw_serial, "[REDACTED]")
        }
        return val
    }
    BEGIN {
        ruser = ENVIRON["PCD_RUSER"]
        rname = ENVIRON["PCD_RNAME"]
        lhost = ENVIRON["PCD_LHOST"]
        hname = ENVIRON["PCD_HNAME"]
        fqdn = ENVIRON["PCD_FQDN"]
        shost = ENVIRON["PCD_SHOST"]
        cname = ENVIRON["PCD_CNAME"]
        hw_uuid = ENVIRON["PCD_HW_UUID"]
        hw_serial = ENVIRON["PCD_HW_SERIAL"]
        redact_ids = ENVIRON["PCD_REDACT_IDS"] + 0

        low_lhost = tolower(lhost)
        low_lhost_local = (low_lhost != "" ? low_lhost ".local" : "")
        low_hname = tolower(hname)
        low_fqdn = tolower(fqdn)
        low_shost = tolower(shost)
        low_hname_short = low_hname
        sub(/\..*$/, "", low_hname_short)
        low_cname = tolower(cname)
        low_cname_ascii = low_cname
        gsub(/\342\200\231/, "\047", low_cname_ascii)
        low_rname = tolower(rname)
        low_ruser = tolower(ruser)
        low_hw_uuid = tolower(hw_uuid)
        low_hw_serial = tolower(hw_serial)

        scrub_lhost = !is_generic_host(low_lhost)
        scrub_fqdn = (!is_generic_host(low_fqdn) && low_fqdn != low_lhost_local)
        scrub_hname = (!is_generic_host(low_hname) && low_hname != low_fqdn && low_hname != low_lhost_local)
        scrub_shost = (!is_generic_host(low_shost) && low_shost != low_lhost)
        scrub_hname_short = (!is_generic_host(low_hname_short) && low_hname_short != low_lhost && low_hname_short != low_shost)
        scrub_cname = (!is_generic_host(low_cname) && low_cname != low_lhost && low_cname != low_hname && low_cname != low_fqdn)
        scrub_cname_ascii = (low_cname_ascii != low_cname && !is_generic_host(low_cname_ascii) && low_cname_ascii != low_lhost && low_cname_ascii != low_hname && low_cname_ascii != low_fqdn)
        scrub_rname = (length(low_rname) >= 4 && low_rname != "root" && low_rname != "shared" && low_rname != "system administrator" && low_rname != low_ruser)
        scrub_ruser_token = !is_generic_user(low_ruser)
        scrub_hw_uuid = (redact_ids == 1 && length(low_hw_uuid) >= 32)
        scrub_hw_serial = (redact_ids == 1 && length(low_hw_serial) >= 8)

        redact_next = 0
        in_data = 0
        hex2 = "[0-9A-Fa-f][0-9A-Fa-f]"
        mac_re = hex2 ":" hex2 ":" hex2 ":" hex2 ":" hex2 ":" hex2
        email_re = "[A-Za-z0-9._%+-]+@[A-Za-z0-9][A-Za-z0-9-]*\\.[A-Za-z0-9.-]*[A-Za-z][A-Za-z]"
        users_seg_re = "[^]/[:space:]\047\"`,;<>()\\\\}]+"
        users_octal_re = "\\\\134/Users\\\\134/" users_seg_re
        users_json_re = "\\\\/Users\\\\/" users_seg_re
        users_plain_re = "/Users/" users_seg_re
        personal_keys = "IOMACAddress|IOEthernetAddress|mac-address|local-mac-address|bluetoothAddress|fmm-mobileme-token-[^<]*|fmm-computer-name|bluetoothActiveControllerInfo|bluetoothInternalControllerInfo|SSID_STR|BSSID|wifi-ssid|kCGSS?ession(Long)?UserNameKey|CGSSessionUniqueSessionUUID|ComputerName|LocalHostName|HostName"
        if (redact_ids == 1) {
            sensitive_re = "<key>(IOPlatformSerialNumber|IOPlatformUUID|serial-number|system-id|SystemID|ap-ecid|ApECID|random-seed|SystemSerialNumber|BoardSerialNumber|custom_serial_number|custom_board_serial_number|MLB|ROM|SystemUUID|kUSBSerialNumberString|USB Serial Number|SerialNumber|OCLP-Spoofed-SN|OCLP-Spoofed-MLB|BridgePatcher-Spoofed-SN|BridgePatcher-Spoofed-MLB|previous-system-uuid|platform-uuid|hardware-uuid|HardwareUUID|PlatformUUID|ThunderboltUUID|" personal_keys ")</key>" # branding: legacy
        } else {
            sensitive_re = "<key>(" personal_keys ")</key>"
        }
    }
    in_data {
        if ($0 ~ /<\/data>/) {
            in_data = 0
        }
        next
    }
    redact_next {
        redact_next = 0
        if ($0 ~ /<string>.*<\/string>/) {
            sub(/<string>.*<\/string>/, "<string>[REDACTED]</string>")
            print
            next
        }
        if ($0 ~ /<data>.*<\/data>/) {
            sub(/<data>.*<\/data>/, "<data></data>")
            print
            next
        }
        if ($0 ~ /<data>/) {
            sub(/<data>.*/, "<data></data>")
            print
            in_data = 1
            next
        }
        print
        next
    }
    {
        if ($0 ~ sensitive_re) {
            redact_next = 1
        } else if (index($0, "<string>") > 0 && index($0, "</string>") > 0) {
            s_open = index($0, "<string>")
            s_close = index($0, "</string>")
            if (s_close > s_open + 8) {
                s_val = substr($0, s_open + 8, s_close - (s_open + 8))
                s_new = scrub_string_value(s_val)
                if (s_new != s_val) {
                    $0 = substr($0, 1, s_open + 7) s_new substr($0, s_close)
                }
            }
        }
        print
    }'
}

sanitize_config_plist() {
    local dst="$1"
    [[ -f "$dst" ]] || return 0

    if [[ $REDACT_IDENTIFIERS -eq 1 ]]; then
        local pb="/usr/libexec/PlistBuddy"
        local -a keys_to_delete=(
            ":PlatformInfo:Generic:SystemSerialNumber"
            ":PlatformInfo:Generic:MLB"
            ":PlatformInfo:Generic:SystemUUID"
            ":PlatformInfo:Generic:ROM"
            ":PlatformInfo:SMBIOS:SystemSerialNumber"
            ":PlatformInfo:SMBIOS:BoardSerialNumber"
            ":PlatformInfo:SMBIOS:SystemUUID"
            ":PlatformInfo:DataHub:SystemSerialNumber"
            ":PlatformInfo:DataHub:SystemUUID"
            ":Misc:Security:ApECID"
            ":NVRAM:Add:4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:OCLP-Spoofed-SN"  # branding: legacy
            ":NVRAM:Add:4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:OCLP-Spoofed-MLB"  # branding: legacy
            ":NVRAM:Add:4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:BridgePatcher-Spoofed-SN"
            ":NVRAM:Add:4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:BridgePatcher-Spoofed-MLB"
        )
        local k
        for k in "${keys_to_delete[@]}"; do
            "$pb" -c "Delete ${k}" "$dst" 2>/dev/null || true
        done
    fi

    # PlatformInfo (serial numbers, MLB, ROM, SystemUUID) and ApECID are kept by default for
    # T2 research unless --redact-identifiers is set; MAC/Wi-Fi/Find My data are always scrubbed.
    local tmp_xml="${dst}.sanitized"
    if /usr/bin/plutil -convert xml1 -o "$tmp_xml" "$dst" 2>/dev/null; then
        sanitize_plist_xml < "$tmp_xml" > "${tmp_xml}.2" && /bin/mv "${tmp_xml}.2" "$dst"
        /bin/rm -f "$tmp_xml"
    fi
}

detect_environment() {
    if [[ -d "/System/Library/BaseSystem" || -d "/System/Installation/CDIS" ]]; then
        IS_RECOVERY=1
    fi

    if [[ $IS_RECOVERY -eq 0 && -z "${SSH_CONNECTION:-}" && -z "${SSH_TTY:-}" && -x "/usr/bin/osascript" ]]; then
        if /usr/bin/pgrep -x WindowServer >/dev/null 2>&1; then
            HAS_GUI=1
        fi
    fi

    if [[ $HAS_GUI -eq 1 && $NON_INTERACTIVE -eq 0 && $FORCE_TERMINAL -eq 0 ]]; then
        USE_DIALOGS=1
    fi
}

ui_choose_from_list() {
    local title="$1"
    local prompt_text="$2"
    shift 2
    local -a items=("$@")

    if [[ $USE_DIALOGS -eq 1 ]]; then
        local chosen
        chosen="$(/usr/bin/osascript - "$title" "$prompt_text" "${items[@]}" <<'APPLESCRIPT' 2>/dev/null
on run argv
    set dlgTitle to item 1 of argv
    set dlgPrompt to item 2 of argv
    set itemList to items 3 thru -1 of argv
    activate
    set picked to choose from list itemList with title dlgTitle with prompt dlgPrompt default items {item 1 of itemList} OK button name "Continue" cancel button name "Skip"
    if picked is false then
        return ""
    else
        return item 1 of picked
    end if
end run
APPLESCRIPT
)"
        print -r -- "$chosen"
        return 0
    fi

    print -r -- "" >&2
    print -r -- "$prompt_text" >&2
    local i=1
    local item
    for item in "${items[@]}"; do
        print -r -- "  ${i}) ${item}" >&2
        ((i++))
    done
    local reply
    printf "Select [1-%d] (Enter to skip): " "${#items[@]}" >&2
    IFS= read -r reply || true
    if [[ "$reply" == <-> && $reply -ge 1 && $reply -le ${#items[@]} ]]; then
        print -r -- "${items[$reply]}"
    else
        print -r -- ""
    fi
}

ui_ask_text() {
    local title="$1"
    local prompt_text="$2"

    if [[ $USE_DIALOGS -eq 1 ]]; then
        local text_out
        text_out="$(/usr/bin/osascript - "$title" "$prompt_text" <<'APPLESCRIPT' 2>/dev/null
on run argv
    set dlgTitle to item 1 of argv
    set dlgPrompt to item 2 of argv
    activate
    try
        set res to display dialog dlgPrompt with title dlgTitle default answer "" buttons {"Skip", "Continue"} default button "Continue"
        if button returned of res is "Skip" then
            return ""
        end if
        return text returned of res
    on error
        return ""
    end try
end run
APPLESCRIPT
)"
        print -r -- "$text_out"
        return 0
    fi

    print -r -- "" >&2
    print -r -- "$prompt_text" >&2
    printf "> " >&2
    local reply
    IFS= read -r reply || true
    print -r -- "$reply"
}

ui_ask_yes_no() {
    local title="$1"
    local prompt_text="$2"
    local yes_btn="${3:-Yes}"
    local no_btn="${4:-No}"

    if [[ $USE_DIALOGS -eq 1 ]]; then
        local btn
        btn="$(/usr/bin/osascript - "$title" "$prompt_text" "$yes_btn" "$no_btn" <<'APPLESCRIPT' 2>/dev/null
on run argv
    set dlgTitle to item 1 of argv
    set dlgPrompt to item 2 of argv
    set yesLabel to item 3 of argv
    set noLabel to item 4 of argv
    activate
    try
        set res to display dialog dlgPrompt with title dlgTitle buttons {noLabel, yesLabel} default button yesLabel
        return button returned of res
    on error
        return noLabel
    end try
end run
APPLESCRIPT
)"
        [[ "$btn" == "$yes_btn" ]]
        return $?
    fi

    print -r -- "" >&2
    print -r -- "$prompt_text" >&2
    printf "[Y/n]: " >&2
    local reply
    IFS= read -r reply || true
    case "${reply:l}" in
        ""|y|yes) return 0 ;;
        *) return 1 ;;
    esac
}

ui_pick_files() {
    local prompt_text="$1"
    if [[ $USE_DIALOGS -eq 1 ]]; then
        /usr/bin/osascript - "$prompt_text" <<'APPLESCRIPT' 2>/dev/null
on run argv
    set dlgPrompt to item 1 of argv
    activate
    try
        set chosenFiles to choose file with prompt dlgPrompt of type {"public.image", "com.adobe.pdf"} with multiple selections allowed
        set outLines to ""
        repeat with f in chosenFiles
            set outLines to outLines & (POSIX path of f) & linefeed
        end repeat
        return outLines
    on error
        return ""
    end try
end run
APPLESCRIPT
        return 0
    fi

    print -r -- "" >&2
    print -r -- "$prompt_text" >&2
    print -r -- "Enter one file path per line (drag-and-drop works in Terminal); empty line to finish:" >&2
    local line
    while true; do
        printf "File path: " >&2
        IFS= read -r line || break
        line="${line# }"
        line="${line% }"
        [[ -z "$line" ]] && break
        line="${line#\'}"
        line="${line%\'}"
        line="${line#\"}"
        line="${line%\"}"
        print -r -- "$line"
    done
}

# Value of a data key of a plist, as the base64 text plutil prints for it
plist_read_data_b64() {
    local plist_path="$1"
    local key_path="$2"
    [[ -f "$plist_path" ]] || return 1
    /usr/bin/plutil -extract "$key_path" xml1 -o - "$plist_path" 2>/dev/null |
        LC_ALL=C /usr/bin/awk '{ends = ($0 ~ /<\/data>/)} /<data>/ {in_d=1; sub(/.*<data>/, "")} in_d {gsub(/[[:space:]]|<\/data>.*/, ""); out = out $0} ends {in_d=0} END {if (out != "") print out; else exit 1}'
}

# OpenCore security and boot settings of a config.plist: the part of an EFI that matters most
# for T2 / SEP research
efi_security_summary() {
    local cfg="$1"
    local k v
    for k in SecureBootModel ApECID Vault ScanPolicy DmgLoading; do
        v="$(plist_read_key "$cfg" "Misc:Security:${k}" || echo "(not set)")"
        print -r -- "Misc/Security/${k}: ${v}"
    done
    v="$(plist_read_key "$cfg" "NVRAM:Add:7C436110-AB2A-4BBB-A880-FE41995C9F82:boot-args" || echo "(not set)")"
    print -r -- "NVRAM/boot-args: ${v}"
    v="$(plist_read_data_b64 "$cfg" "NVRAM.Add.7C436110-AB2A-4BBB-A880-FE41995C9F82.csr-active-config" || echo "(not set)")"
    print -r -- "NVRAM/csr-active-config (base64): ${v}"
    v="$(plist_read_key "$cfg" "NVRAM:Add:${PATCHER_NVRAM_GUID}:${PATCHER_NVRAM_PREFIX}Version" || plist_read_key "$cfg" "NVRAM:Add:${PATCHER_NVRAM_GUID}:${LEGACY_NVRAM_PREFIX}Version" || echo "(not set)")"
    print -r -- "Patcher version in EFI: ${v}"
}

# Query concise disk bus/location/media metadata for a device identifier or mount path.
# Sets EFI_META_DEV, EFI_META_WHOLE, EFI_META_PROTO, EFI_META_LOC, EFI_META_MEDIA, EFI_META_VOLNAME, EFI_META_SIZE, EFI_META_TAG.
query_disk_metadata() {
    local target="$1"
    EFI_META_DEV=""
    EFI_META_WHOLE=""
    EFI_META_PROTO=""
    EFI_META_LOC=""
    EFI_META_MEDIA=""
    EFI_META_VOLNAME=""
    EFI_META_SIZE=""
    EFI_META_TAG=""
    [[ -n "$target" ]] || return 1

    local info whole_info phys_store phys_info
    info="$(/usr/sbin/diskutil info "$target" 2>/dev/null || true)"
    [[ -n "$info" ]] || return 1

    EFI_META_DEV="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Device Identifier:/ {print $2; exit}')"
    EFI_META_WHOLE="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Part of Whole:/ {print $2; exit}')"
    EFI_META_PROTO="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Protocol:/ {print $2; exit}')"
    EFI_META_LOC="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Device Location:/ {print $2; exit}')"
    EFI_META_MEDIA="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Device \/ Media Name:/ {print $2; exit}')"
    EFI_META_VOLNAME="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Volume Name:/ {print $2; exit}')"
    EFI_META_SIZE="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Disk Size:/ {print $2; exit}')"
    phys_store="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/APFS Physical Store:/ {print $2; exit}')"

    local media_dev="$EFI_META_WHOLE"
    if [[ -n "$phys_store" ]]; then
        phys_info="$(/usr/sbin/diskutil info "$phys_store" 2>/dev/null || true)"
        local phys_whole
        phys_whole="$(print -r -- "$phys_info" | LC_ALL=C /usr/bin/awk -F': *' '/Part of Whole:/ {print $2; exit}')"
        [[ -n "$phys_whole" ]] && media_dev="$phys_whole"
    fi
    if [[ -z "$EFI_META_MEDIA" && -n "$media_dev" ]]; then
        whole_info="$(/usr/sbin/diskutil info "$media_dev" 2>/dev/null || true)"
        EFI_META_MEDIA="$(print -r -- "$whole_info" | LC_ALL=C /usr/bin/awk -F': *' '/Device \/ Media Name:/ {print $2; exit}')"
        [[ -z "$EFI_META_PROTO" ]] && EFI_META_PROTO="$(print -r -- "$whole_info" | LC_ALL=C /usr/bin/awk -F': *' '/Protocol:/ {print $2; exit}')"
        [[ -z "$EFI_META_LOC" ]] && EFI_META_LOC="$(print -r -- "$whole_info" | LC_ALL=C /usr/bin/awk -F': *' '/Device Location:/ {print $2; exit}')"
    fi

    local parts=""
    [[ -n "$EFI_META_LOC" ]] && parts="$EFI_META_LOC"
    if [[ -n "$EFI_META_PROTO" ]]; then
        parts="${parts:+${parts}, }${EFI_META_PROTO}"
    fi
    if [[ -n "$EFI_META_MEDIA" ]]; then
        parts="${parts:+${parts} — }${EFI_META_MEDIA}"
    fi
    EFI_META_TAG="$parts"
    return 0
}

# Resolve an APFS System + Data volume pair using APFS Volume Group UUID when available
# (macOS 10.15+), falling back cleanly to "<vol> - Data" suffix matching on 10.13-10.14 or HFS+.
resolve_apfs_volume_pair() {
    local target="$1"
    RESOLVED_SYS_ROOT="$target"
    RESOLVED_DATA_ROOT="$target"
    RESOLVED_VOL_GROUP=""
    RESOLVED_CONTAINER=""
    RESOLVED_BUS_PROTOCOL=""
    RESOLVED_DEVICE_LOC=""
    RESOLVED_MEDIA_NAME=""

    [[ -n "$target" && -d "$target" ]] || return 1

    local info
    info="$(/usr/sbin/diskutil info "$target" 2>/dev/null || true)"
    if [[ -n "$info" ]]; then
        RESOLVED_VOL_GROUP="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/APFS Volume Group:/ {print $2; exit}')"
        RESOLVED_CONTAINER="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/APFS Container:/ {print $2; exit}')"
        RESOLVED_BUS_PROTOCOL="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Protocol:/ {print $2; exit}')"
        RESOLVED_DEVICE_LOC="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Device Location:/ {print $2; exit}')"
    fi
    if query_disk_metadata "$target"; then
        [[ -z "$RESOLVED_BUS_PROTOCOL" ]] && RESOLVED_BUS_PROTOCOL="$EFI_META_PROTO"
        [[ -z "$RESOLVED_DEVICE_LOC" ]] && RESOLVED_DEVICE_LOC="$EFI_META_LOC"
        RESOLVED_MEDIA_NAME="$EFI_META_MEDIA"
    fi

    if [[ -n "$RESOLVED_VOL_GROUP" ]]; then
        local vg_out sys_dev data_dev mp
        if [[ -n "$RESOLVED_CONTAINER" ]]; then
            vg_out="$(/usr/sbin/diskutil apfs listVolumeGroups "$RESOLVED_CONTAINER" 2>/dev/null || true)"
        else
            vg_out="$(/usr/sbin/diskutil apfs listVolumeGroups 2>/dev/null || true)"
        fi
        if [[ -n "$vg_out" ]]; then
            sys_dev="$(print -r -- "$vg_out" | LC_ALL=C /usr/bin/awk -v g="$RESOLVED_VOL_GROUP" '
                /Volume Group / { in_g = (index($0, g) > 0); next }
                in_g && /APFS Volume Disk \(Role\):/ && /\(System\)/ { print $5; exit }
            ')"
            data_dev="$(print -r -- "$vg_out" | LC_ALL=C /usr/bin/awk -v g="$RESOLVED_VOL_GROUP" '
                /Volume Group / { in_g = (index($0, g) > 0); next }
                in_g && /APFS Volume Disk \(Role\):/ && /\(Data\)/ { print $5; exit }
            ')"
            if [[ -n "$sys_dev" ]]; then
                mp="$(/usr/sbin/diskutil info "$sys_dev" 2>/dev/null | LC_ALL=C /usr/bin/awk -F': *' '/Mount Point:/ {print $2; exit}')"
                [[ -n "$mp" && -d "$mp" ]] && RESOLVED_SYS_ROOT="$mp"
            fi
            if [[ -n "$data_dev" ]]; then
                mp="$(/usr/sbin/diskutil info "$data_dev" 2>/dev/null | LC_ALL=C /usr/bin/awk -F': *' '/Mount Point:/ {print $2; exit}')"
                [[ -n "$mp" && -d "$mp" ]] && RESOLVED_DATA_ROOT="$mp"
            fi
        fi
    fi

    if [[ "$RESOLVED_SYS_ROOT" == "$RESOLVED_DATA_ROOT" ]]; then
        if [[ -d "${target} - Data" ]]; then
            RESOLVED_DATA_ROOT="${target} - Data"
        elif [[ "$target" == *" - Data" && -d "${target% - Data}" ]]; then
            RESOLVED_SYS_ROOT="${target% - Data}"
        fi
    fi
    return 0
}

capture_efi_tree_from() {
    local efi_root="$1"
    local tag="$2"
    local out_base="$3"
    local efi_dev="${4:-}"

    [[ -d "$efi_root" ]] || return 1

    local found_anything=0
    local dst="$out_base/$tag"
    local f base
    local meta_target="${efi_dev:-$efi_root}"
    local has_meta=0
    if query_disk_metadata "$meta_target"; then
        has_meta=1
    fi

    for f in \
        "$efi_root"/opencore-*.txt "$efi_root"/EFI/opencore-*.txt "$efi_root"/EFI/OC/opencore-*.txt \
        "$efi_root"/Lilu_*.txt "$efi_root"/EFI/Lilu_*.txt "$efi_root"/EFI/OC/Lilu_*.txt
    do
        [[ -f "$f" ]] || continue
        /bin/mkdir -p "$dst"
        base="${f:t}"
        sanitize_text < "$f" > "$dst/${base}"
        ((OC_LOG_COUNT++))
        found_anything=1
    done

    if [[ -d "$efi_root/EFI/OC" ]]; then
        /bin/mkdir -p "$dst"
        if [[ -f "$efi_root/EFI/OC/config.plist" ]]; then
            /bin/cp "$efi_root/EFI/OC/config.plist" "$dst/config.plist" 2>/dev/null || true
            efi_security_summary "$dst/config.plist" | sanitize_text > "$dst/security.txt"
            sanitize_config_plist "$dst/config.plist"
        fi
        {
            print -r -- "Source: $efi_root"
            if [[ $has_meta -eq 1 ]]; then
                print -r -- "Disk: ${EFI_META_DEV:-unknown} | ${EFI_META_LOC:-unknown} | ${EFI_META_PROTO:-unknown} | ${EFI_META_MEDIA:-unknown}"
            fi
            print -r -- ""
            print -r -- "=== ACPI ==="
            /bin/ls -la "$efi_root/EFI/OC/ACPI" 2>&1 || true
            print -r -- ""
            print -r -- "=== Drivers ==="
            /bin/ls -la "$efi_root/EFI/OC/Drivers" 2>&1 || true
            print -r -- ""
            print -r -- "=== Tools ==="
            /bin/ls -la "$efi_root/EFI/OC/Tools" 2>&1 || true
            print -r -- ""
            print -r -- "=== Kexts & Versions ==="
            local kext kver kbid
            for kext in "$efi_root"/EFI/OC/Kexts/*.kext; do
                [[ -d "$kext" ]] || continue
                kver="$(plist_read_key "$kext/Contents/Info.plist" "CFBundleShortVersionString" || plist_read_key "$kext/Contents/Info.plist" "CFBundleVersion" || echo "unknown")"
                kbid="$(plist_read_key "$kext/Contents/Info.plist" "CFBundleIdentifier" || echo "unknown")"
                print -r -- "  ${kext:t} | ${kver} | ${kbid}"
            done
            print -r -- ""
            print -r -- "=== EFI/OC Tree (depth 4) ==="
            /usr/bin/find "$efi_root/EFI/OC" -maxdepth 4 2>&1 | LC_ALL=C /usr/bin/sort || true
        } | sanitize_text > "$dst/inventory.txt"
        ((EFI_COUNT++))
        found_anything=1
    fi

    if [[ $found_anything -eq 1 && $has_meta -eq 1 ]]; then
        {
            print -r -- "Device Identifier: ${EFI_META_DEV:-unknown}"
            print -r -- "Parent Whole Disk: ${EFI_META_WHOLE:-unknown}"
            print -r -- "Device Location: ${EFI_META_LOC:-unknown}"
            print -r -- "Protocol: ${EFI_META_PROTO:-unknown}"
            print -r -- "Media Name: ${EFI_META_MEDIA:-unknown}"
            print -r -- "Volume Name: ${EFI_META_VOLNAME:-unknown}"
            print -r -- "Disk Size: ${EFI_META_SIZE:-unknown}"
        } | sanitize_text > "$dst/disk_info.txt"
    fi

    [[ $found_anything -eq 1 ]]
}

scan_boot_efi_sbgmfns() {
    local boot_efi="$1"
    if [[ ! -f "$boot_efi" ]]; then
        print -r -- "$boot_efi: not found"
        return 0
    fi
    if [[ ! -r "$boot_efi" ]]; then
        print -r -- "$boot_efi: not readable"
        return 0
    fi
    if [[ -x "/usr/bin/perl" ]]; then
        /usr/bin/perl -e '
            my $p = shift @ARGV;
            open my $fh, "<:raw", $p or do { print "$p: unreadable ($!)\n"; exit 0; };
            local $/;
            my $b = <$fh>;
            my @off;
            while ($b =~ /\x4c\x89\xf2\xff\x50\x48\x48\x89\xc7\x48\x85\xc0\x0f\x88.{4}\x48\x83\x3d.{4}\x00\x0f\x84/sg) {
                push @off, sprintf("0x%x", $-[0]);
            }
            printf "%s: matches=%d offsets=%s\n", $p, scalar(@off), (@off ? join(",", @off) : "none");
        ' "$boot_efi" 2>&1 || true
    else
        print -r -- "$boot_efi: /usr/bin/perl unavailable; SBGMFNS scan skipped"
    fi
}

nvram_get_raw_value() {
    local key="$1"
    local raw val
    raw="$(/usr/sbin/nvram "$key" 2>/dev/null)" || return 1
    [[ -z "$raw" ]] && return 1
    val="${raw#*$'\t'}"
    val="${val//$'\r'/}"
    print -r -- "$val"
}

parse_options_file() {
    local opt_file="$1"
    if [[ ! -f "$opt_file" || ! -r "$opt_file" ]]; then
        print -r -- "Options file not readable: $opt_file" >&2
        exit 1
    fi
    local opt_line opt_key opt_val
    while IFS= read -r opt_line || [[ -n "$opt_line" ]]; do
        opt_line="${opt_line//$'\r'/}"
        [[ -z "$opt_line" || "$opt_line" == \#* ]] && continue
        [[ "$opt_line" == *=* ]] || continue
        opt_key="${opt_line%%=*}"
        opt_val="${opt_line#*=}"
        case "$opt_key" in
            OUT) OUT_DIR="$opt_val" ;;
            TARGET) TARGET_VOL="$opt_val" ;;
            EFI) [[ -n "$opt_val" ]] && EXTRA_EFIS+=("$opt_val") ;;
            ATTACH) [[ -n "$opt_val" ]] && ATTACH_FILES+=("$opt_val") ;;
            STAGE) ISSUE_STAGE="$opt_val" ;;
            NOTE) ISSUE_NOTE="$opt_val" ;;
            SCREENSHOT_MODE) SCREENSHOT_MODE="$opt_val" ;;
            LOG_WINDOW) LOG_WINDOW="$opt_val" ;;
            NO_UNIFIED_LOG) [[ "$opt_val" == "1" || "$opt_val" == "true" ]] && INCLUDE_UNIFIED_LOG=0 ;;
            NO_SUDO) [[ "$opt_val" == "1" || "$opt_val" == "true" ]] && SUDO_MODE="no" ;;
            SUDO) [[ "$opt_val" == "1" || "$opt_val" == "true" ]] && SUDO_MODE="yes" ;;
            NO_REVEAL) [[ "$opt_val" == "1" || "$opt_val" == "true" ]] && REVEAL_OUTPUT=0 ;;
            NO_SPLIT) [[ "$opt_val" == "1" || "$opt_val" == "true" ]] && SPLIT_MB=0 ;;
            REDACT_IDENTIFIERS) [[ "$opt_val" == "1" || "$opt_val" == "true" ]] && REDACT_IDENTIFIERS=1 ;;
            SYSDIAGNOSE) [[ "$opt_val" == "1" || "$opt_val" == "true" ]] && INCLUDE_SYSDIAGNOSE=1 ;;
            OPENCORE_LOGS_ONLY) OPENCORE_LOGS_ONLY_DIR="$opt_val" ;;
            OPENCORE_LOGS_OWNER) OPENCORE_LOGS_OWNER="$opt_val" ;;
            OWNER_UID_GID) OWNER_UID_GID="$opt_val" ;;
            CALLER_USER) [[ -n "$opt_val" ]] && { REAL_USER="$opt_val"; resolve_real_full_name; } ;;
            CALLER_HOME) [[ -n "$opt_val" && -d "$opt_val" ]] && REAL_HOME="$opt_val" ;;
            PROGRESS_LOG) PROGRESS_LOG="$opt_val" ;;
            HEALTH_AUDIT) [[ "$opt_val" == "1" || "$opt_val" == "true" ]] && HEALTH_AUDIT_MODE=1 ;;
            HEALTH_WINDOW) [[ -n "$opt_val" ]] && HEALTH_WINDOW="$opt_val" ;;
            HEALTH_OUT) [[ -n "$opt_val" ]] && HEALTH_OUT="$opt_val" ;;
            UPLOAD_HEALTH) [[ "$opt_val" == "1" || "$opt_val" == "true" ]] && UPLOAD_HEALTH=1 ;;
        esac
    done < "$opt_file"
}

run_opencore_logs_only() {
    local dest_dir="$1"
    if [[ -z "$dest_dir" ]]; then
        print -r -- "Missing destination directory for --opencore-logs-only" >&2
        exit 1
    fi
    /bin/mkdir -p "$dest_dir"

    # Cleanup trap state must be script-global: zsh clears function locals
    # before running an EXIT trap when the function exits.
    _OCLOGS_TEMP_MOUNTS=()
    _OCLOGS_CLEANUP_DONE=0
    _OCLOGS_MNT_ROOT="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/patchcraft-oclogs.XXXXXX")"

    cleanup_oclogs() {
        (( _OCLOGS_CLEANUP_DONE )) && return 0
        _OCLOGS_CLEANUP_DONE=1
        local mp
        for mp in "${_OCLOGS_TEMP_MOUNTS[@]}"; do
            /usr/sbin/diskutil unmount "$mp" >/dev/null 2>&1 || /usr/sbin/diskutil unmount force "$mp" >/dev/null 2>&1 || true
            /bin/rmdir "$mp" 2>/dev/null || true
        done
        [[ -n "$_OCLOGS_MNT_ROOT" && -d "$_OCLOGS_MNT_ROOT" ]] && /bin/rmdir "$_OCLOGS_MNT_ROOT" 2>/dev/null || true
    }
    trap cleanup_oclogs EXIT
    trap 'cleanup_oclogs; exit 130' INT
    trap 'cleanup_oclogs; exit 143' TERM

    local copied=0
    local max_bytes=$(( 10 * 1024 * 1024 ))
    local copy_from_root
    copy_from_root() {
        local root="$1"
        local tag="$2"
        local lf fsize dst
        for lf in \
            "$root"/opencore-*.txt(N) "$root"/EFI/opencore-*.txt(N) "$root"/EFI/OC/opencore-*.txt(N) \
            "$root"/Lilu_*.txt(N) "$root"/EFI/Lilu_*.txt(N) "$root"/EFI/OC/Lilu_*.txt(N)
        do
            [[ -f "$lf" && ! -L "$lf" && -r "$lf" ]] || continue
            fsize="$(/usr/bin/stat -f%z "$lf" 2>/dev/null || echo 0)"
            [[ "$fsize" == <-> && $fsize -le $max_bytes ]] || continue
            dst="$dest_dir/${tag}_${lf:t}"
            if /bin/cp "$lf" "$dst" 2>/dev/null; then
                /bin/chmod 0644 "$dst" 2>/dev/null || true
                if [[ -n "$OPENCORE_LOGS_OWNER" && $EUID -eq 0 ]]; then
                    /usr/sbin/chown "$OPENCORE_LOGS_OWNER" "$dst" 2>/dev/null || true
                fi
                print -r -- "COPIED_OC_LOG: $dst"
                [[ -n "$PROGRESS_LOG" ]] && print -r -- "COPIED_OC_LOG: $dst" >> "$PROGRESS_LOG" 2>/dev/null || true
                ((copied++))
            fi
        done
    }

    local -a efi_devs
    efi_devs=(${(f)"$(/usr/sbin/diskutil list 2>/dev/null | LC_ALL=C /usr/bin/awk '/^[[:space:]]*[0-9]+:[[:space:]]+EFI[[:space:]]/ {print $NF}')"})
    local dev info mounted mpoint tmp_mp
    for dev in "${efi_devs[@]}"; do
        [[ "$dev" == disk* ]] || continue
        info="$(/usr/sbin/diskutil info "$dev" 2>/dev/null || true)"
        mounted="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Mounted:/ {print $2; exit}')"
        mpoint="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Mount Point:/ {print $2; exit}')"
        if [[ "$mounted" == "Yes" && -n "$mpoint" && -d "$mpoint" ]]; then
            copy_from_root "$mpoint" "$dev"
        elif [[ $EUID -eq 0 ]]; then
            tmp_mp="$_OCLOGS_MNT_ROOT/$dev"
            /bin/mkdir -p "$tmp_mp"
            if /usr/sbin/diskutil mount readOnly nobrowse -mountPoint "$tmp_mp" "$dev" >/dev/null 2>&1; then
                _OCLOGS_TEMP_MOUNTS+=("$tmp_mp")
                copy_from_root "$tmp_mp" "$dev"
                /usr/sbin/diskutil unmount "$tmp_mp" >/dev/null 2>&1 || /usr/sbin/diskutil unmount force "$tmp_mp" >/dev/null 2>&1 || true
                /bin/rmdir "$tmp_mp" 2>/dev/null || true
            else
                /bin/rmdir "$tmp_mp" 2>/dev/null || true
            fi
        fi
    done

    if [[ -n "$OPENCORE_LOGS_OWNER" && $EUID -eq 0 && -d "$dest_dir" ]]; then
        /usr/sbin/chown "$OPENCORE_LOGS_OWNER" "$dest_dir" 2>/dev/null || true
    fi
    print -r -- "OPENCORE_LOGS_COPIED: $copied"
    exit 0
}

# Copy a bounded subset of an offline volume's /private/var/db/diagnostics store
# (version.plist, timesync, and newest Special/HighVolume/Persist .tracev3 files) so
# /usr/bin/log show --directory can decode it offline without copying uuidtext.
copy_offline_diagnostics_store() {
    local src_dir="$1"
    local dst_dir="$2"
    local max_bytes="${3:-$OFFLINE_DIAG_MAX_BYTES}"

    [[ -d "$src_dir" && ! -L "$src_dir" && -r "$src_dir" ]] || return 1
    [[ "$max_bytes" == <-> && $max_bytes -gt 0 ]] || return 1

    local total_bytes=0 trace_count=0 f fsize
    /bin/rm -rf "$dst_dir"
    /bin/mkdir -p "$dst_dir/Persist" "$dst_dir/Special" "$dst_dir/HighVolume" "$dst_dir/timesync"

    if [[ -f "$src_dir/version.plist" && ! -L "$src_dir/version.plist" && -r "$src_dir/version.plist" ]]; then
        fsize="$(/usr/bin/stat -f%z "$src_dir/version.plist" 2>/dev/null || echo 0)"
        if [[ "$fsize" == <-> && $fsize -gt 0 && $fsize -le 1048576 && $(( total_bytes + fsize )) -le $max_bytes ]]; then
            if /bin/cp -X "$src_dir/version.plist" "$dst_dir/version.plist" 2>/dev/null; then
                total_bytes=$(( total_bytes + fsize ))
            fi
        fi
    fi

    if [[ -d "$src_dir/timesync" && ! -L "$src_dir/timesync" && -r "$src_dir/timesync" ]]; then
        local ts_limit=$(( 4 * 1024 * 1024 ))
        local ts_bytes=0
        for f in "$src_dir"/timesync/*.timesync(N.om); do
            [[ -f "$f" && ! -L "$f" && -r "$f" ]] || continue
            fsize="$(/usr/bin/stat -f%z "$f" 2>/dev/null || echo 0)"
            [[ "$fsize" == <-> && $fsize -gt 0 ]] || continue
            if (( ts_bytes + fsize > ts_limit || total_bytes + fsize > max_bytes )); then
                break
            fi
            if /bin/cp -X "$f" "$dst_dir/timesync/${f:t}" 2>/dev/null; then
                ts_bytes=$(( ts_bytes + fsize ))
                total_bytes=$(( total_bytes + fsize ))
            fi
        done
    fi

    local special_limit=$(( max_bytes / 4 ))
    local highvol_limit=$(( max_bytes / 12 ))
    local bucket bucket_limit bucket_bytes
    for bucket in Special HighVolume Persist; do
        [[ -d "$src_dir/$bucket" && ! -L "$src_dir/$bucket" && -r "$src_dir/$bucket" ]] || continue
        case "$bucket" in
            Special)    bucket_limit=$special_limit ;;
            HighVolume) bucket_limit=$highvol_limit ;;
            Persist)    bucket_limit=$(( max_bytes - total_bytes )) ;;
        esac
        bucket_bytes=0
        for f in "$src_dir/$bucket"/*.tracev3(N.om); do
            [[ -f "$f" && ! -L "$f" && -r "$f" ]] || continue
            fsize="$(/usr/bin/stat -f%z "$f" 2>/dev/null || echo 0)"
            [[ "$fsize" == <-> && $fsize -gt 0 ]] || continue
            if (( total_bytes + fsize > max_bytes || bucket_bytes + fsize > bucket_limit )); then
                break
            fi
            if /bin/cp -X "$f" "$dst_dir/$bucket/${f:t}" 2>/dev/null; then
                bucket_bytes=$(( bucket_bytes + fsize ))
                total_bytes=$(( total_bytes + fsize ))
                ((trace_count++))
            fi
        done
    done

    if (( trace_count == 0 )); then
        /bin/rm -rf "$dst_dir"
        return 1
    fi

    local sub
    for sub in Persist Special HighVolume timesync; do
        /bin/rmdir "$dst_dir/$sub" 2>/dev/null || true
    done
    return 0
}

# Split an oversized full unified log into <= chunk_mb parts so no single zip member
# blows past triage safety limits (including when --no-split or --upload is active).
chunk_unified_full_log() {
    local src_log="$1"
    local chunk_mb="$2"
    local out_dir="${src_log:h}"
    local tmp_dir="${WORK_DIR:-$out_dir}/unified_chunks"

    [[ -f "$src_log" && "$chunk_mb" == <-> && $chunk_mb -gt 0 ]] || return 1

    /bin/rm -rf "$tmp_dir"
    /bin/mkdir -p "$tmp_dir"
    if ! /usr/bin/split -b "${chunk_mb}m" -a 3 "$src_log" "$tmp_dir/part_"; then
        /bin/rm -rf "$tmp_dir"
        return 1
    fi

    /bin/rm -f "$out_dir"/unified_boot_full_part*.log
    local part_idx=0 cf part_num
    for cf in "$tmp_dir"/part_*; do
        [[ -f "$cf" ]] || continue
        ((part_idx++))
        part_num="$(/usr/bin/printf '%03d' "$part_idx")"
        /bin/mv "$cf" "$out_dir/unified_boot_full_part${part_num}.log"
    done
    /bin/rm -rf "$tmp_dir"

    if (( part_idx > 0 )); then
        /bin/rm -f "$src_log"
        print -r -- "$part_idx"
        return 0
    fi
    return 1
}

# Extract the GPT partition UUID from OpenCore's UEFI Device Path boot-path NVRAM value
# (e.g. .../HD(4,GPT,142F7946-FC08-48B2-9474-D8D3EDC48752,0xE8F6600,0x11D00)/EFI\OC\OpenCore.efi).
extract_boot_path_gpt_uuid() {
    local raw_path="$1"
    [[ -n "$raw_path" ]] || return 1
    local uuid
    uuid="$(print -r -- "$raw_path" | LC_ALL=C /usr/bin/awk '
        BEGIN {
            h4 = "[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]"
            h8 = h4 h4
            h12 = h4 h4 h4
            pat = "[Hh][Dd]\\([0-9]+,[Gg][Pp][Tt]," h8 "-" h4 "-" h4 "-" h4 "-" h12 "[,)]"
        }
        {
            if (match($0, pat)) {
                seg = substr($0, RSTART, RLENGTH)
                sub(/^[Hh][Dd]\([0-9]+,[Gg][Pp][Tt],/, "", seg)
                sub(/[,)]$/, "", seg)
                print toupper(seg)
                exit
            }
        }
    ')"
    [[ -n "$uuid" ]] || return 1
    print -r -- "$uuid"
}

# Match a GPT partition UUID to its BSD slice (diskXsY) from `ioreg -r -c IOMedia` output.
parse_ioreg_iomedia_uuid_to_bsd() {
    local target_uuid="$1"
    [[ -n "$target_uuid" ]] || return 1
    LC_ALL=C /usr/bin/awk -v raw_target="$target_uuid" '
        BEGIN {
            target = toupper(raw_target)
            found = 0
        }
        function flush_node() {
            if (bsd ~ /^disk[0-9]+s[0-9]+$/ && toupper(uuid) == target) {
                print bsd
                found = 1
            }
            bsd = ""
            uuid = ""
        }
        /^[[:space:]|]*\+-o / {
            flush_node()
            if (found) exit
        }
        /^[[:space:]|]*"BSD Name"[[:space:]]*=[[:space:]]*"[^"]+"/ {
            line = $0
            sub(/.*"BSD Name"[[:space:]]*=[[:space:]]*"/, "", line)
            sub(/".*/, "", line)
            bsd = line
        }
        /^[[:space:]|]*"UUID"[[:space:]]*=[[:space:]]*"[^"]+"/ {
            line = $0
            sub(/.*"UUID"[[:space:]]*=[[:space:]]*"/, "", line)
            sub(/".*/, "", line)
            uuid = line
        }
        END {
            if (!found) flush_node()
        }
    '
}

# Resolve a GPT partition UUID to a strict BSD partition slice identifier (diskXsY).
resolve_boot_path_device() {
    local uuid="$1"
    [[ -n "$uuid" ]] || return 1
    local dev="" info=""
    info="$(/usr/sbin/diskutil info "$uuid" 2>/dev/null || true)"
    if [[ -n "$info" ]]; then
        dev="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/^[[:space:]]*Device Identifier:/ {v = $2; gsub(/[[:space:]]+$/, "", v); print v; exit}')"
    fi
    if [[ ! "$dev" =~ '^disk[0-9]+s[0-9]+$' ]]; then
        dev="$(/usr/sbin/ioreg -r -c IOMedia 2>/dev/null | parse_ioreg_iomedia_uuid_to_bsd "$uuid" || true)"
    fi
    [[ "$dev" =~ '^disk[0-9]+s[0-9]+$' ]] || return 1
    print -r -- "$dev"
}

# Guard read-only mounting of non-ESP boot-path partitions: allow FAT/ExFAT/HFS/EFI
# bootable filesystems and refuse APFS containers, NTFS, Recovery, or raw reserved slices.
is_safe_boot_path_disk_info() {
    local info="$1"
    [[ -n "$info" ]] || return 1
    print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '
        /^[[:space:]]*Partition Type:/ { v = $2; gsub(/[[:space:]]+$/, "", v); ptype = tolower(v) }
        /^[[:space:]]*File System Personality:/ { v = $2; gsub(/[[:space:]]+$/, "", v); fs = tolower(v) }
        /^[[:space:]]*Type \(Bundle\):/ { v = $2; gsub(/[[:space:]]+$/, "", v); bundle = tolower(v) }
        END {
            if (ptype ~ /^apple_apfs/ || ptype == "apple_corestorage" || ptype ~ /^apple_raid/ || ptype == "microsoft reserved" || ptype == "windows recovery") {
                exit 1
            }
            if (fs ~ /apfs/ || fs ~ /ntfs/ || bundle == "apfs" || bundle ~ /ntfs/) {
                exit 1
            }
            if (ptype == "efi" || ptype == "apple_hfs" || bundle == "msdos" || bundle == "exfat" || bundle == "hfs" || fs ~ /fat/ || fs ~ /ms-dos/ || fs ~ /hfs/) {
                exit 0
            }
            exit 1
        }
    '
}

# Read-only root helper invoked once via osascript or sudo when user approves elevation.
run_privileged_helper() {
    local priv_dir="$1"
    local caller_uid="$2"
    local caller_gid="$3"
    local offline_target="${4:-}"
    local collect_offline_diag="${5:-1}"

    if [[ $EUID -ne 0 ]]; then
        print -r -- "Privileged helper requires root." >&2
        exit 1
    fi

    /bin/mkdir -p "$priv_dir/efi" "$priv_dir/var_log" "$priv_dir/diagnostic_reports" "$priv_dir/offline_var_log" "$priv_dir/offline_diag"

    # Cleanup trap state must be script-global: zsh clears function locals
    # before running an EXIT trap when the function exits.
    _PRIV_DIR="$priv_dir"
    _PRIV_CALLER_UID="$caller_uid"
    _PRIV_CALLER_GID="$caller_gid"
    _PRIV_TEMP_MOUNTS=()
    _PRIV_CLEANUP_DONE=0
    _PRIV_MNT_ROOT="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/patchcraft-diag-efi.XXXXXX")"

    cleanup_priv() {
        (( _PRIV_CLEANUP_DONE )) && return 0
        _PRIV_CLEANUP_DONE=1
        local mp
        for mp in "${_PRIV_TEMP_MOUNTS[@]}"; do
            /usr/sbin/diskutil unmount "$mp" >/dev/null 2>&1 || /usr/sbin/diskutil unmount force "$mp" >/dev/null 2>&1 || true
            /bin/rmdir "$mp" 2>/dev/null || true
        done
        [[ -n "$_PRIV_MNT_ROOT" && -d "$_PRIV_MNT_ROOT" ]] && /bin/rmdir "$_PRIV_MNT_ROOT" 2>/dev/null || true
        if [[ -n "$_PRIV_CALLER_UID" && -n "$_PRIV_CALLER_GID" && -d "$_PRIV_DIR" ]]; then
            /usr/sbin/chown -R "${_PRIV_CALLER_UID}:${_PRIV_CALLER_GID}" "$_PRIV_DIR" 2>/dev/null || true
            /bin/chmod -R u+rwX "$_PRIV_DIR" 2>/dev/null || true
        fi
    }
    trap cleanup_priv EXIT
    trap 'cleanup_priv; exit 130' INT
    trap 'cleanup_priv; exit 143' TERM

    /sbin/dmesg > "$priv_dir/dmesg.raw" 2>&1 || true

    local disc_log="$priv_dir/efi_discovery.txt"
    : > "$disc_log"
    local -a efi_devs
    efi_devs=(${(f)"$(/usr/sbin/diskutil list 2>/dev/null | LC_ALL=C /usr/bin/awk '/^[[:space:]]*[0-9]+:[[:space:]]+EFI[[:space:]]/ {print $NF}')"})

    typeset -A seen_efi_devs
    local dev info mounted mpoint tmp_mp disk_tag
    for dev in "${efi_devs[@]}"; do
        [[ "$dev" == disk* ]] || continue
        seen_efi_devs[$dev]=1
        info="$(/usr/sbin/diskutil info "$dev" 2>/dev/null || true)"
        mounted="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Mounted:/ {print $2; exit}')"
        mpoint="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Mount Point:/ {print $2; exit}')"
        disk_tag=""
        if query_disk_metadata "$dev" && [[ -n "$EFI_META_TAG" ]]; then
            disk_tag=" [${EFI_META_TAG}]"
        fi

        if [[ "$mounted" == "Yes" && -n "$mpoint" && -d "$mpoint" ]]; then
            print -r -- "${dev}${disk_tag}: already mounted at $mpoint" >> "$disc_log"
            if capture_efi_tree_from "$mpoint" "esp_${dev}" "$priv_dir/efi" "$dev"; then
                print -r -- "  -> captured EFI/OpenCore data" >> "$disc_log"
            else
                print -r -- "  -> no EFI/OC or OpenCore logs present" >> "$disc_log"
            fi
        else
            tmp_mp="$_PRIV_MNT_ROOT/$dev"
            /bin/mkdir -p "$tmp_mp"
            if /usr/sbin/diskutil mount readOnly nobrowse -mountPoint "$tmp_mp" "$dev" >/dev/null 2>&1; then
                _PRIV_TEMP_MOUNTS+=("$tmp_mp")
                print -r -- "${dev}${disk_tag}: temporarily mounted read-only (nobrowse)" >> "$disc_log"
                if capture_efi_tree_from "$tmp_mp" "esp_${dev}" "$priv_dir/efi" "$dev"; then
                    print -r -- "  -> captured EFI/OpenCore data" >> "$disc_log"
                else
                    print -r -- "  -> no EFI/OC or OpenCore logs present" >> "$disc_log"
                fi
                /usr/sbin/diskutil unmount "$tmp_mp" >/dev/null 2>&1 || /usr/sbin/diskutil unmount force "$tmp_mp" >/dev/null 2>&1 || true
                /bin/rmdir "$tmp_mp" 2>/dev/null || true
            else
                print -r -- "${dev}${disk_tag}: failed to mount read-only" >> "$disc_log"
                /bin/rmdir "$tmp_mp" 2>/dev/null || true
            fi
        fi
    done

    # Also inspect the booted OpenCore partition from NVRAM boot-path when OpenCore is
    # installed on a non-ESP partition (e.g. a dedicated FAT32 Microsoft Basic Data slice).
    local boot_path boot_uuid boot_dev
    boot_path="$(nvram_get_clean "${PATCHER_NVRAM_GUID}:boot-path" || true)"
    if boot_uuid="$(extract_boot_path_gpt_uuid "$boot_path")"; then
        boot_dev="$(resolve_boot_path_device "$boot_uuid" || true)"
        if [[ -z "$boot_dev" ]]; then
            print -r -- "Booted OpenCore partition (boot-path GPT UUID ${boot_uuid}): device not resolved" >> "$disc_log"
        elif [[ -n "${seen_efi_devs[$boot_dev]:-}" ]]; then
            print -r -- "${boot_dev} (boot-path): already inspected in EFI pass" >> "$disc_log"
        else
            seen_efi_devs[$boot_dev]=1
            info="$(/usr/sbin/diskutil info "$boot_dev" 2>/dev/null || true)"
            mounted="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Mounted:/ {print $2; exit}')"
            mpoint="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '/Mount Point:/ {print $2; exit}')"
            disk_tag=""
            if query_disk_metadata "$boot_dev" && [[ -n "$EFI_META_TAG" ]]; then
                disk_tag=" [${EFI_META_TAG}]"
            fi

            if [[ "$mounted" == "Yes" && -n "$mpoint" && -d "$mpoint" ]]; then
                print -r -- "${boot_dev}${disk_tag} (boot-path): already mounted at $mpoint" >> "$disc_log"
                if capture_efi_tree_from "$mpoint" "boot_${boot_dev}" "$priv_dir/efi" "$boot_dev"; then
                    print -r -- "  -> captured EFI/OpenCore data" >> "$disc_log"
                else
                    print -r -- "  -> no EFI/OC or OpenCore logs present" >> "$disc_log"
                fi
            elif is_safe_boot_path_disk_info "$info"; then
                tmp_mp="$_PRIV_MNT_ROOT/boot_${boot_dev}"
                /bin/mkdir -p "$tmp_mp"
                if /usr/sbin/diskutil mount readOnly nobrowse -mountPoint "$tmp_mp" "$boot_dev" >/dev/null 2>&1; then
                    _PRIV_TEMP_MOUNTS+=("$tmp_mp")
                    print -r -- "${boot_dev}${disk_tag} (boot-path): temporarily mounted read-only (nobrowse)" >> "$disc_log"
                    if capture_efi_tree_from "$tmp_mp" "boot_${boot_dev}" "$priv_dir/efi" "$boot_dev"; then
                        print -r -- "  -> captured EFI/OpenCore data" >> "$disc_log"
                    else
                        print -r -- "  -> no EFI/OC or OpenCore logs present" >> "$disc_log"
                    fi
                    /usr/sbin/diskutil unmount "$tmp_mp" >/dev/null 2>&1 || /usr/sbin/diskutil unmount force "$tmp_mp" >/dev/null 2>&1 || true
                    /bin/rmdir "$tmp_mp" 2>/dev/null || true
                else
                    print -r -- "${boot_dev}${disk_tag} (boot-path): failed to mount read-only" >> "$disc_log"
                    /bin/rmdir "$tmp_mp" 2>/dev/null || true
                fi
            else
                print -r -- "${boot_dev}${disk_tag} (boot-path): skipped read-only mount (unsupported filesystem)" >> "$disc_log"
            fi
        fi
    fi

    local lf
    for lf in /private/var/log/install.log /private/var/log/system.log /private/var/log/wifi.log /private/var/log/fsck_apfs.log /private/var/log/fsck_hfs.log /private/var/log/kernel.log; do
        [[ -f "$lf" && -r "$lf" ]] || continue
        /usr/bin/tail -n 25000 "$lf" > "$priv_dir/var_log/${lf:t}" 2>/dev/null || true
    done

    local df
    typeset -a diag_files=(
        /Library/Logs/DiagnosticReports/*.panic(N.om[1,25])
        /Library/Logs/DiagnosticReports/*.gpuRestart(N.om[1,15])
        /Library/Logs/DiagnosticReports/*Bridge*(N.om[1,20])
        /Library/Logs/DiagnosticReports/*SEP*(N.om[1,20])
        /Library/Logs/DiagnosticReports/*.ips(N.om[1,40])
        /Library/Logs/DiagnosticReports/*.crash(N.om[1,25])
        /Library/Logs/DiagnosticReports/*.diag(N.om[1,15])
        /Library/Logs/DiagnosticReports/Retired/*.panic(N.om[1,10])
    )
    for df in "${diag_files[@]}"; do
        [[ -f "$df" && -r "$df" ]] || continue
        /bin/cp "$df" "$priv_dir/diagnostic_reports/${df:t}" 2>/dev/null || true
    done
    for df in /Library/Logs/DiagnosticReports/ProxiedDevice-Bridge/*(N.om[1,25]); do
        [[ -f "$df" && -r "$df" ]] || continue
        /bin/cp "$df" "$priv_dir/diagnostic_reports/ProxiedDevice-Bridge_${df:t}" 2>/dev/null || true
    done
    for df in /private/var/db/PanicReporter/*(N.om[1,15]); do
        [[ -f "$df" && -r "$df" ]] || continue
        /bin/cp "$df" "$priv_dir/diagnostic_reports/PanicReporter_${df:t}" 2>/dev/null || true
    done

    # Unconditional APFS Preboot read-only scan (succeeds even when encrypted Data won't mount)
    local -a all_pb_devs=()
    all_pb_devs=(${(f)"$(/usr/sbin/diskutil apfs list 2>/dev/null | LC_ALL=C /usr/bin/awk '/APFS Volume Disk \(Role\):.*\(Preboot\)/ {print $5}')"})
    if (( ${#all_pb_devs} > 0 )); then
        {
            local pb_d pbi pbm pbp tmp_pbm pb_u pv pbd
            for pb_d in "${all_pb_devs[@]}"; do
                [[ "$pb_d" == disk* ]] || continue
                pbi="$(/usr/sbin/diskutil info "$pb_d" 2>/dev/null || true)"
                pbm="$(print -r -- "$pbi" | LC_ALL=C /usr/bin/awk -F': *' '/Mounted:/ {print $2; exit}')"
                pbp="$(print -r -- "$pbi" | LC_ALL=C /usr/bin/awk -F': *' '/Mount Point:/ {print $2; exit}')"
                tmp_pbm=""
                if [[ "$pbm" != "Yes" || -z "$pbp" || ! -d "$pbp" ]]; then
                    tmp_pbm="$_PRIV_MNT_ROOT/allpb_${pb_d}"
                    /bin/mkdir -p "$tmp_pbm"
                    if /usr/sbin/diskutil mount readOnly nobrowse -mountPoint "$tmp_pbm" "$pb_d" >/dev/null 2>&1; then
                        _PRIV_TEMP_MOUNTS+=("$tmp_pbm")
                        pbp="$tmp_pbm"
                    else
                        pbp=""
                        /bin/rmdir "$tmp_pbm" 2>/dev/null || true
                        tmp_pbm=""
                    fi
                fi
                if [[ -n "$pbp" && -d "$pbp" ]]; then
                    for pb_u in "$pbp"/*(/N); do
                        [[ -d "$pb_u/usr/standalone" || -d "$pb_u/System/Library/CoreServices" ]] || continue
                        pv="$(plist_read_key "$pb_u/System/Library/CoreServices/SystemVersion.plist" "ProductVersion" || echo "unknown")"
                        pbd="$(plist_read_key "$pb_u/System/Library/CoreServices/SystemVersion.plist" "ProductBuildVersion" || echo "?")"
                        print -r -- "--- Preboot Volume: ${pb_u:t} (macOS ${pv} ${pbd}, device ${pb_d}) ---"
                        typeset -a apb_im4ms=("$pb_u"/usr/standalone/OS.dmg.root_hash.*.im4m(N))
                        if (( ${#apb_im4ms} > 0 )); then
                            /bin/ls -la "${apb_im4ms[@]}" 2>&1 || true
                        else
                            print -r -- "  (none)"
                        fi
                        if [[ -f "$pb_u/System/Library/CoreServices/boot.efi" ]]; then
                            scan_boot_efi_sbgmfns "$pb_u/System/Library/CoreServices/boot.efi"
                        fi
                    done
                    if [[ -n "$tmp_pbm" ]]; then
                        /usr/sbin/diskutil unmount "$tmp_pbm" >/dev/null 2>&1 || /usr/sbin/diskutil unmount force "$tmp_pbm" >/dev/null 2>&1 || true
                        /bin/rmdir "$tmp_pbm" 2>/dev/null || true
                    fi
                else
                    print -r -- "Preboot ${pb_d}: failed to mount read-only"
                fi
            done
        } > "$priv_dir/all_preboot.txt"
    fi

    if [[ -n "$offline_target" && -d "$offline_target" ]]; then
        resolve_apfs_volume_pair "$offline_target"
        local sys_root="$RESOLVED_SYS_ROOT"
        local data_root="$RESOLVED_DATA_ROOT"
        for lf in "$data_root"/private/var/log/install.log "$data_root"/private/var/log/system.log "$data_root"/private/var/log/wifi.log "$data_root"/private/var/log/fsck_apfs.log; do
            [[ -f "$lf" && -r "$lf" ]] || continue
            /usr/bin/tail -n 25000 "$lf" > "$priv_dir/offline_var_log/${lf:t}" 2>/dev/null || true
        done
        typeset -a off_diags=(
            "$data_root"/Library/Logs/DiagnosticReports/*.panic(N.om[1,25])
            "$data_root"/Library/Logs/DiagnosticReports/*.gpuRestart(N.om[1,15])
            "$data_root"/Library/Logs/DiagnosticReports/*Bridge*(N.om[1,20])
            "$data_root"/Library/Logs/DiagnosticReports/*SEP*(N.om[1,20])
            "$data_root"/Library/Logs/DiagnosticReports/*.ips(N.om[1,30])
            "$data_root"/Library/Logs/DiagnosticReports/*.crash(N.om[1,20])
        )
        for df in "${off_diags[@]}"; do
            [[ -f "$df" && -r "$df" ]] || continue
            /bin/cp "$df" "$priv_dir/offline_diag/${df:t}" 2>/dev/null || true
        done
        for df in "$data_root"/Library/Logs/DiagnosticReports/ProxiedDevice-Bridge/*(N.om[1,25]); do
            [[ -f "$df" && -r "$df" ]] || continue
            /bin/cp "$df" "$priv_dir/offline_diag/ProxiedDevice-Bridge_${df:t}" 2>/dev/null || true
        done
        for df in "$data_root"/private/var/db/PanicReporter/*(N.om[1,15]); do
            [[ -f "$df" && -r "$df" ]] || continue
            /bin/cp "$df" "$priv_dir/offline_diag/PanicReporter_${df:t}" 2>/dev/null || true
        done
        if [[ "$collect_offline_diag" == "1" && -d "$data_root/private/var/db/diagnostics" ]]; then
            copy_offline_diagnostics_store "$data_root/private/var/db/diagnostics" "$priv_dir/offline_diagnostics" || true
        fi

        # Read-only file system check of the panic install, the verify half of Disk Utility's
        # First Aid (diskutil verifyVolume never repairs)
        local vv
        typeset -U verify_vols=("$sys_root" "$data_root")
        for vv in "${verify_vols[@]}"; do
            print -r -- "=== diskutil verifyVolume $vv ===" >> "$priv_dir/offline_verify.txt"
            /usr/sbin/diskutil verifyVolume "$vv" >> "$priv_dir/offline_verify.txt" 2>&1
            print -r -- "exit code: $?" >> "$priv_dir/offline_verify.txt"
            print -r -- "" >> "$priv_dir/offline_verify.txt"
        done
    fi

    exit 0
}

prompt_issue_context() {
    [[ $NON_INTERACTIVE -eq 1 ]] && return 0

    if [[ -z "$ISSUE_STAGE" ]]; then
        local -a stages=(
            "Building or installing OpenCore EFI"
            "macOS installer download or USB creation"
            "Installing macOS (Stage 1 installer)"
            "macOS Update Assistant (Stage 2 installer)"
            "Booting macOS (pre-login / kernel panic)"
            "T2 Mac: SEP / AppleKeyStore / bridgeOS panic or hang"
            "Post-install root patching"
            "Graphics / Metal / OpenCL / Video acceleration"
            "Wi-Fi / Bluetooth / Audio / USB / Hardware"
            "GUI / Settings / Updater"
            "Other"
        )
        ISSUE_STAGE="$(ui_choose_from_list "PatchCraft Diagnostics" "Where does the issue happen? (Optional — click Skip to leave blank)" "${stages[@]}")"
    fi

    if [[ -z "$ISSUE_NOTE" ]]; then
        ISSUE_NOTE="$(ui_ask_text "PatchCraft Diagnostics" "Briefly describe what went wrong (optional — included in SUMMARY.md):")"
    fi
}

# Asks which macOS install the kernel panic happened on, in RecoveryOS and in a booted macOS
# alike: the panic is often on another install (ie. a patched macOS that doesn't boot any more)
# than the one the collector runs on. Picking another volume collects its panic reports and logs
# as the offline target (see collect_offline_target). Only mounted volumes can be listed.
prompt_panic_volume() {
    [[ -n "$TARGET_VOL" ]] && return 0
    [[ $NON_INTERACTIVE -eq 1 ]] && return 0

    local current_label=""
    if [[ $IS_RECOVERY -eq 0 ]]; then
        local cur_ver
        cur_ver="$(/usr/bin/sw_vers -productVersion 2>/dev/null || echo "unknown version")"
        current_label="The macOS running now (macOS ${cur_ver})"
    fi

    local -a labels=() paths=()
    typeset -A seen_vgroups=()
    local vol ver label bus_tag vinfo vg_id
    for vol in /Volumes/*; do
        [[ -d "$vol" ]] || continue
        [[ "$vol" == "/Volumes/macOS Base System" ]] && continue
        # The running system shows up in /Volumes as a link to /
        [[ "${vol:A}" == "/" ]] && continue
        vinfo="$(/usr/sbin/diskutil info "$vol" 2>/dev/null || true)"
        # Skip mounted disk images / OSInternal cryptex volumes
        if print -r -- "$vinfo" | /usr/bin/grep -qE 'Protocol: +Disk Image|Media OS Use Only: +Yes'; then
            continue
        fi
        # Deduplicate APFS System+Data pairs by APFS Volume Group (falling back to " - Data")
        vg_id="$(print -r -- "$vinfo" | LC_ALL=C /usr/bin/awk -F': *' '/APFS Volume Group:/ {print $2; exit}')"
        if [[ -n "$vg_id" ]]; then
            if [[ -n "${seen_vgroups[$vg_id]:-}" ]]; then
                continue
            fi
            if [[ ! -f "$vol/System/Library/CoreServices/SystemVersion.plist" ]]; then
                resolve_apfs_volume_pair "$vol"
                if [[ "$RESOLVED_SYS_ROOT" != "$vol" && -f "$RESOLVED_SYS_ROOT/System/Library/CoreServices/SystemVersion.plist" ]]; then
                    continue
                fi
            fi
            seen_vgroups[$vg_id]=1
        elif [[ "$vol" == *" - Data" && -d "${vol% - Data}" && -f "${vol% - Data}/System/Library/CoreServices/SystemVersion.plist" ]]; then
            continue
        fi

        bus_tag=""
        if query_disk_metadata "$vol"; then
            local loc_str="${EFI_META_LOC:-}"
            local pro_str="${EFI_META_PROTO:-}"
            if [[ -n "$loc_str" && -n "$pro_str" ]]; then
                bus_tag=" — ${loc_str} ${pro_str}"
            elif [[ -n "$loc_str$pro_str" ]]; then
                bus_tag=" — ${loc_str}${pro_str}"
            fi
        fi

        if [[ -f "$vol/System/Library/CoreServices/SystemVersion.plist" ]]; then
            ver="$(plist_read_key "$vol/System/Library/CoreServices/SystemVersion.plist" "ProductVersion" || echo "unknown version")"
            label="${vol:t} (macOS ${ver}${bus_tag})"
        elif [[ -d "$vol/macOS Install Data" ]]; then
            label="${vol:t} (Stage 1/2 Install Data${bus_tag})"
        elif [[ -d "$vol/Library/Logs/DiagnosticReports" || -d "$vol/Users" ]]; then
            label="${vol:t} (data volume${bus_tag})"
        elif print -r -- "$vinfo" | /usr/bin/grep -qE 'Type \(Bundle\): +apfs|File System Personality: +APFS'; then
            # An APFS volume without macOS, ie. an install that never finished: still worth a drive report
            label="${vol:t} (APFS, no macOS found${bus_tag})"
        else
            continue
        fi
        labels+=("$label")
        paths+=("$vol")
    done

    if [[ -z "$current_label" && ${#labels[@]} -eq 0 ]]; then
        log_warn "No installed macOS volume is mounted; mount it in Disk Utility to collect its panic reports."
        return 0
    fi

    local -a choices=()
    [[ -n "$current_label" ]] && choices+=("$current_label")
    choices+=("${labels[@]}")
    local skip_label="Don't know / skip"
    choices+=("$skip_label")

    local title="PatchCraft Diagnostics"
    [[ $IS_RECOVERY -eq 1 ]] && title="PatchCraft Diagnostics (Recovery)"
    local picked
    picked="$(ui_choose_from_list "$title" "Which macOS install are you troubleshooting? (Not listed? Mount/unlock it in Disk Utility first.)" "${choices[@]}")"

    local i
    for (( i = 1; i <= ${#labels[@]}; i++ )); do
        if [[ "$picked" == "${labels[$i]}" ]]; then
            TARGET_VOL="${paths[$i]}"
            log_msg "Kernel panic install: ${labels[$i]}"
            return 0
        fi
    done
    if [[ -n "$current_label" && "$picked" == "$current_label" ]]; then
        log_msg "Kernel panic install: the macOS running now"
    fi
}

run_optional_elevation() {
    local priv_dir="$WORK_DIR/privileged"
    /bin/mkdir -p "$priv_dir"

    local uid gid priv_collect_off_diag=1
    uid="$(/usr/bin/id -u)"
    gid="$(/usr/bin/id -g)"
    if [[ $INCLUDE_UNIFIED_LOG -eq 0 || $REDACT_IDENTIFIERS -eq 1 ]]; then
        priv_collect_off_diag=0
    fi

    if [[ $EUID -eq 0 ]]; then
        ELEVATED=1
        ELEVATION_METHOD="already_root"
        log_msg "Running as root; collecting EFI partitions, dmesg, and protected system logs."
        /bin/zsh "$SCRIPT_PATH" --privileged-helper "$priv_dir" "$uid" "$gid" "$TARGET_VOL" "$priv_collect_off_diag" || log_warn "Privileged helper exited with errors"
        record_section "elevation" "ok" "already_root"
        return 0
    fi

    if [[ "$SUDO_MODE" == "no" ]]; then
        log_msg "Admin elevation disabled (--no-sudo); using unprivileged read-only collection."
        record_section "elevation" "skipped" "disabled via --no-sudo"
        return 0
    fi

    local do_elevate=0
    if [[ "$SUDO_MODE" == "yes" ]]; then
        do_elevate=1
    elif [[ $NON_INTERACTIVE -eq 1 ]]; then
        do_elevate=0
        log_msg "Non-interactive mode without --sudo; skipping admin elevation."
        record_section "elevation" "skipped" "non-interactive without --sudo"
        return 0
    else
        local msg="Grant one-time administrator access for deeper diagnostics?

With admin access, the collector will:
- Mount unmounted EFI partitions read-only to copy sanitized config.plist & OpenCore logs (then unmount them back)
- Capture kernel dmesg and protected /var/log entries

If you click Skip, all standard hardware, patcher, crash, and unified logs are still collected."
        if ui_ask_yes_no "PatchCraft Diagnostics - Optional Admin Access" "$msg" "Grant Admin Access" "Skip"; then
            do_elevate=1
        else
            log_msg "User skipped admin elevation; continuing with unprivileged read-only capture."
            record_section "elevation" "skipped" "declined by user"
            return 0
        fi
    fi

    if [[ $do_elevate -eq 1 ]]; then
        log_msg "Requesting one-time admin authorization for read-only EFI/dmesg capture..."
        if [[ $USE_DIALOGS -eq 1 ]]; then
            if /usr/bin/osascript - "$SCRIPT_PATH" "$priv_dir" "$uid" "$gid" "$TARGET_VOL" "$priv_collect_off_diag" <<'APPLESCRIPT' >/dev/null 2>&1
on run argv
    set scriptPath to item 1 of argv
    set privDir to item 2 of argv
    set uidStr to item 3 of argv
    set gidStr to item 4 of argv
    set targetVol to item 5 of argv
    set collectOffDiag to item 6 of argv
    set cmd to "/bin/zsh " & quoted form of scriptPath & " --privileged-helper " & quoted form of privDir & " " & quoted form of uidStr & " " & quoted form of gidStr & " " & quoted form of targetVol & " " & quoted form of collectOffDiag
    do shell script cmd with administrator privileges
end run
APPLESCRIPT
            then
                ELEVATED=1
                ELEVATION_METHOD="osascript"
                record_section "elevation" "ok" "osascript administrator privileges"
            else
                log_warn "Admin authorization was canceled or failed; falling back to unprivileged collection."
                record_section "elevation" "fallback" "authorization canceled or failed"
            fi
        else
            if /usr/bin/sudo /bin/zsh "$SCRIPT_PATH" --privileged-helper "$priv_dir" "$uid" "$gid" "$TARGET_VOL" "$priv_collect_off_diag"; then
                ELEVATED=1
                ELEVATION_METHOD="sudo"
                record_section "elevation" "ok" "sudo"
            else
                log_warn "sudo authorization failed; falling back to unprivileged collection."
                record_section "elevation" "fallback" "sudo failed"
            fi
            /usr/bin/sudo -k 2>/dev/null || true
        fi
    fi
}

count_displays() {
    local count
    count="$(/usr/sbin/system_profiler SPDisplaysDataType 2>/dev/null | /usr/bin/grep -c "Resolution:" || true)"
    if [[ "$count" != <-> || $count -lt 1 ]]; then
        count=1
    fi
    print -r -- "$count"
}

attach_image_file() {
    local src="$1"
    local dst_dir="$STAGE_DIR/screenshots"
    [[ -f "$src" ]] || { log_warn "Attached file not found: $src"; return 1; }
    /bin/mkdir -p "$dst_dir"
    ((ATTACHED_COUNT++))
    local ext="${src:e:l}"
    [[ -z "$ext" ]] && ext="img"
    local clean_base
    clean_base="$(print -r -- "${src:t:r}" | /usr/bin/tr -cd 'A-Za-z0-9._-' | /usr/bin/cut -c1-48)"
    [[ -z "$clean_base" ]] && clean_base="image"
    local dst="$dst_dir/attached_${ATTACHED_COUNT}_${clean_base}.${ext}"
    if /bin/cp "$src" "$dst" 2>/dev/null; then
        log_msg "Attached image: ${dst:t}"
        return 0
    fi
    log_warn "Failed to copy attached file: $src"
    return 1
}

capture_fullscreen_displays() {
    local dst_dir="$STAGE_DIR/screenshots"
    /bin/mkdir -p "$dst_dir"

    local n_disp i
    n_disp="$(count_displays)"
    local -a targets=()
    for ((i = 1; i <= n_disp; i++)); do
        targets+=("$dst_dir/screen_display_${i}.png")
    done

    /bin/sleep 1
    if /usr/sbin/screencapture -x -t png "${targets[@]}" 2>/dev/null; then
        local f
        for f in "${targets[@]}"; do
            if [[ -s "$f" ]]; then
                ((SCREENSHOT_COUNT++))
                log_msg "Captured screenshot: ${f:t}"
            else
                /bin/rm -f "$f"
            fi
        done
    else
        log_warn "screencapture full-screen capture returned non-zero status"
    fi
}

capture_interactive_screenshots() {
    local dst_dir="$STAGE_DIR/screenshots"
    /bin/mkdir -p "$dst_dir"

    local idx=1
    while true; do
        local out_png="$dst_dir/screen_selection_${idx}.png"
        log_msg "Select a window or screen region (press Space to toggle window mode, Esc to cancel)..."
        if /usr/sbin/screencapture -i -t png "$out_png" 2>/dev/null && [[ -s "$out_png" ]]; then
            ((SCREENSHOT_COUNT++))
            log_msg "Captured interactive screenshot: ${out_png:t}"
            ((idx++))
        else
            /bin/rm -f "$out_png"
            break
        fi

        if [[ $NON_INTERACTIVE -eq 1 ]]; then
            break
        fi
        if ! ui_ask_yes_no "PatchCraft Diagnostics - Screenshots" "Take another window or region screenshot?" "Take Another" "Done"; then
            break
        fi
    done
}

collect_screenshots() {
    local dst_dir="$STAGE_DIR/screenshots"
    local -a info_lines=()

    local f
    for f in "${ATTACH_FILES[@]}"; do
        attach_image_file "$f" || true
    done

    if [[ "$SCREENSHOT_MODE" == "none" ]]; then
        info_lines+=("Capture mode: none (--no-screenshots)")
        if [[ $ATTACHED_COUNT -gt 0 ]]; then
            /bin/mkdir -p "$dst_dir"
            {
                printf '%s\n' "${info_lines[@]}"
                print -r -- "Captured live screenshots: 0"
                print -r -- "Attached image files: $ATTACHED_COUNT"
            } > "$dst_dir/screenshots_info.txt"
            record_section "screenshots" "ok" "0 captured, $ATTACHED_COUNT attached"
        else
            record_section "screenshots" "skipped" "disabled via --no-screenshots"
        fi
        return 0
    fi

    if [[ $HAS_GUI -eq 0 ]]; then
        log_msg "No active GUI session (RecoveryOS or SSH); skipping live screenshot capture."
        info_lines+=("Capture mode: skipped (headless/RecoveryOS/SSH)")
        if [[ $ATTACHED_COUNT -gt 0 ]]; then
            /bin/mkdir -p "$dst_dir"
            {
                printf '%s\n' "${info_lines[@]}"
                print -r -- "Captured live screenshots: 0"
                print -r -- "Attached image files: $ATTACHED_COUNT"
            } > "$dst_dir/screenshots_info.txt"
            record_section "screenshots" "ok" "headless; $ATTACHED_COUNT attached"
        else
            record_section "screenshots" "skipped" "no GUI session"
        fi
        return 0
    fi

    local effective_mode="$SCREENSHOT_MODE"
    if [[ "$effective_mode" == "ask" ]]; then
        if [[ $NON_INTERACTIVE -eq 1 ]]; then
            effective_mode="none"
        else
            local -a choices=(
                "Capture full screen (all displays)"
                "Select specific window or region"
                "Attach existing photo or screenshot file(s)"
                "Skip screenshots"
            )
            local prompt_text="Include screenshots or photos of the issue?

Note: On macOS 10.15+, macOS may ask for Screen Recording permission for Terminal so other app windows appear. If only your wallpaper is captured, grant Terminal access in System Settings > Privacy & Security, or choose Attach existing photo."
            local picked
            picked="$(ui_choose_from_list "PatchCraft Diagnostics - Screenshots" "$prompt_text" "${choices[@]}")"
            case "$picked" in
                "Capture full screen (all displays)") effective_mode="full" ;;
                "Select specific window or region") effective_mode="interactive" ;;
                "Attach existing photo or screenshot file(s)") effective_mode="attach" ;;
                *) effective_mode="none" ;;
            esac
        fi
    fi

    case "$effective_mode" in
        full)
            info_lines+=("Capture mode: full screen (all displays)")
            capture_fullscreen_displays
            if [[ $NON_INTERACTIVE -eq 0 ]]; then
                if ui_ask_yes_no "PatchCraft Diagnostics - Attach Photos" "Also attach an existing screenshot or phone photo (e.g. boot/panic screen)?" "Attach File(s)" "No"; then
                    local extra_paths p
                    extra_paths="$(ui_pick_files "Select screenshots or photos to include:")"
                    while IFS= read -r p; do
                        [[ -n "$p" ]] && attach_image_file "$p"
                    done <<< "$extra_paths"
                fi
            fi
            ;;
        interactive)
            info_lines+=("Capture mode: interactive selection/window")
            capture_interactive_screenshots
            if [[ $NON_INTERACTIVE -eq 0 ]]; then
                if ui_ask_yes_no "PatchCraft Diagnostics - Attach Photos" "Also attach an existing screenshot or phone photo (e.g. boot/panic screen)?" "Attach File(s)" "No"; then
                    local extra_paths p
                    extra_paths="$(ui_pick_files "Select screenshots or photos to include:")"
                    while IFS= read -r p; do
                        [[ -n "$p" ]] && attach_image_file "$p"
                    done <<< "$extra_paths"
                fi
            fi
            ;;
        attach)
            info_lines+=("Capture mode: attached existing image(s)")
            local extra_paths p
            extra_paths="$(ui_pick_files "Select screenshots or photos to include:")"
            while IFS= read -r p; do
                [[ -n "$p" ]] && attach_image_file "$p"
            done <<< "$extra_paths"
            ;;
        none)
            info_lines+=("Capture mode: skipped")
            ;;
    esac

    if [[ $SCREENSHOT_COUNT -gt 0 || $ATTACHED_COUNT -gt 0 ]]; then
        /bin/mkdir -p "$dst_dir"
        {
            printf '%s\n' "${info_lines[@]}"
            print -r -- "Captured live screenshots: $SCREENSHOT_COUNT"
            print -r -- "Attached image files: $ATTACHED_COUNT"
            print -r -- "Permission note: On macOS 10.15+, live screenshots require Screen Recording permission for Terminal to include non-Terminal windows."
            print -r -- ""
            print -r -- "Files:"
            /bin/ls -lh "$dst_dir" 2>/dev/null | sanitize_text || true
        } > "$dst_dir/screenshots_info.txt"
        record_section "screenshots" "ok" "$SCREENSHOT_COUNT captured, $ATTACHED_COUNT attached"
    else
        record_section "screenshots" "skipped" "none captured or attached"
    fi
}

collect_hardware() {
    log_msg "Collecting hardware specifications and IORegistry dumps..."
    /bin/mkdir -p "$STAGE_DIR/hardware"

    local reported_model real_model build_model reported_board real_board
    reported_model="$(/usr/sbin/sysctl -n hw.model 2>/dev/null || echo "Unknown")"
    real_model="$(nvram_get_clean "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:oem-product" || echo "")"
    [[ -z "$real_model" ]] && real_model="$reported_model"
    build_model="$(patcher_nvram_get Model || echo "Not set")"
    reported_board="$(/usr/sbin/ioreg -l -p IODeviceTree -d 2 2>/dev/null | LC_ALL=C /usr/bin/awk -F'"' '/"board-id"/ {print $4; exit}')"
    real_board="$(nvram_get_clean "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:oem-board" || echo "")"
    [[ -z "$real_board" ]] && real_board="${reported_board:-Unknown}"

    local cpu_brand cpu_cores mem_bytes mem_gb os_ver os_build xnu_rel
    cpu_brand="$(/usr/sbin/sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "Unknown")"
    cpu_cores="$(/usr/sbin/sysctl -n hw.ncpu 2>/dev/null || echo "Unknown")"
    mem_bytes="$(/usr/sbin/sysctl -n hw.memsize 2>/dev/null || echo "0")"
    mem_gb="Unknown"
    if [[ "$mem_bytes" == <-> && $mem_bytes -gt 0 ]]; then
        mem_gb="$(( mem_bytes / 1073741824 )) GB"
    fi
    os_ver="$(/usr/bin/sw_vers -productVersion 2>/dev/null || echo "Unknown")"
    os_build="$(/usr/bin/sw_vers -buildVersion 2>/dev/null || echo "Unknown")"
    xnu_rel="$(/usr/bin/uname -r 2>/dev/null || echo "Unknown")"

    local avail_types
    avail_types="$(/usr/sbin/system_profiler -listDataTypes 2>/dev/null || true)"
    local -a desired_types=(
        SPHardwareDataType
        SPSoftwareDataType
        SPDisplaysDataType
        SPPCIDataType
        SPMemoryDataType
        SPNVMeDataType
        SPSerialATADataType
        SPStorageDataType
        SPAudioDataType
        SPEthernetDataType
        SPAirPortDataType
        SPBluetoothDataType
        SPNetworkDataType
        SPThunderboltDataType
        SPiBridgeDataType
        SPUSBHostDataType
        SPUSBDataType
        SPPowerDataType
        SPExtensionsDataType
    )
    local -a active_types=()
    local dt
    for dt in "${desired_types[@]}"; do
        if print -r -- "$avail_types" | /usr/bin/grep -qx "$dt"; then
            active_types+=("$dt")
        fi
    done

    if [[ ${#active_types[@]} -gt 0 ]]; then
        /usr/sbin/system_profiler -timeout 20 "${active_types[@]}" 2>&1 | sanitize_text > "$STAGE_DIR/hardware/system_profiler.txt"
    else
        print -r -- "system_profiler datatypes unavailable" > "$STAGE_DIR/hardware/system_profiler.txt"
    fi

    {
        print -r -- "=== Identity & OS ==="
        print -r -- "Real Mac Model:      $real_model"
        print -r -- "Reported SMBIOS:     $reported_model"
        print -r -- "Build Model:    $build_model"
        print -r -- "Real Board ID:       $real_board"
        print -r -- "Reported Board ID:   ${reported_board:-Unknown}"
        print -r -- "macOS Version:       $os_ver ($os_build)"
        print -r -- "XNU Kernel:          $xnu_rel"
        print -r -- "Environment:         $([[ $IS_RECOVERY -eq 1 ]] && echo "RecoveryOS/Installer" || echo "macOS Desktop/Shell")"
        print -r -- ""
        print -r -- "=== CPU & Memory ==="
        print -r -- "CPU:                 $cpu_brand ($cpu_cores logical cores)"
        print -r -- "Memory:              $mem_gb"
        print -r -- "CPU Features:        $(/usr/sbin/sysctl -n machdep.cpu.features 2>/dev/null || echo "N/A")"
        print -r -- "CPU Leaf7 Features:  $(/usr/sbin/sysctl -n machdep.cpu.leaf7_features 2>/dev/null || echo "N/A")"
        print -r -- ""
        print -r -- "=== Graphics / Displays (from system_profiler) ==="
        LC_ALL=C /usr/bin/awk '/^Graphics\/Displays:/ {in_sec=1; print; next} in_sec && /^[A-Za-z]/ {in_sec=0} in_sec {print}' "$STAGE_DIR/hardware/system_profiler.txt" 2>/dev/null || true
        print -r -- ""
        print -r -- "=== PCI Devices (Vendor:Device & Class) ==="
        /usr/sbin/ioreg -l -w0 -c IOPCIDevice 2>/dev/null | LC_ALL=C /usr/bin/awk '
            /\+-o / {
                if (name != "" && vid != "") {
                    printf "  %-28s vendor=%-8s device=%-8s class=%-10s ioname=%s\n", name, vid, did, cls, ioname
                }
                name = $0; sub(/.*\+-o /, "", name); sub(/  <.*/, "", name)
                vid = ""; did = ""; cls = ""; ioname = ""
            }
            /"vendor-id" = </ { vid = $0; sub(/.*</, "", vid); sub(/>.*/, "", vid) }
            /"device-id" = </ { did = $0; sub(/.*</, "", did); sub(/>.*/, "", did) }
            /"class-code" = </ { cls = $0; sub(/.*</, "", cls); sub(/>.*/, "", cls) }
            /"IOName" = "/ { ioname = $0; sub(/.*"IOName" = "/, "", ioname); sub(/".*/, "", ioname) }
            END {
                if (name != "" && vid != "") {
                    printf "  %-28s vendor=%-8s device=%-8s class=%-10s ioname=%s\n", name, vid, did, cls, ioname
                }
            }'
        print -r -- ""
        print -r -- "=== IODeviceTree Top-Level Model & Board ==="
        /usr/sbin/ioreg -l -p IODeviceTree -d 2 2>/dev/null | /usr/bin/grep -E '"(model|board-id|compatible)"' | sanitize_text || true
    } | sanitize_text > "$STAGE_DIR/hardware/hardware_summary.txt"

    {
        /usr/sbin/sysctl hw machdep.cpu kern.osversion kern.osrelease kern.version kern.boottime kern.bootargs 2>&1 || true
    } | sanitize_text > "$STAGE_DIR/hardware/sysctl.txt"

    /usr/sbin/ioreg -a -l -c IOPCIDevice -r 2>/dev/null | sanitize_plist_xml > "$STAGE_DIR/hardware/ioreg_pci.plist" || true
    /usr/sbin/ioreg -a -l -p IODeviceTree 2>/dev/null | sanitize_plist_xml > "$STAGE_DIR/hardware/ioreg_devicetree.plist" || true
    /usr/sbin/ioreg -a -l -c AppleUSBXHCIPCI -r 2>/dev/null | sanitize_plist_xml > "$STAGE_DIR/hardware/ioreg_usb_xhci.plist" || true
    /usr/sbin/ioreg -a -l -c AppleUSBXHCI -r 2>/dev/null | sanitize_plist_xml > "$STAGE_DIR/hardware/ioreg_usb_xhci_all.plist" || true
    /usr/sbin/ioreg -a -l -c AppleUSBHostController -r 2>/dev/null | sanitize_plist_xml > "$STAGE_DIR/hardware/ioreg_usb_hosts.plist" || true
    /usr/sbin/ioreg -a -l -c IOUSBHostDevice -r 2>/dev/null | sanitize_plist_xml > "$STAGE_DIR/hardware/ioreg_usb_devices.plist" || true

    local cls
    {
        for cls in IOAccelerator IODisplayConnect AppleGraphicsDeviceControl AMDFramebuffer AMDRadeonX4000 AMDRadeonX5000 AMDRadeonX6000 IntelFramebuffer NVDA; do
            print -r -- "=== ioreg class: $cls ==="
            /usr/sbin/ioreg -l -w0 -c "$cls" -r 2>&1 || true
            print -r -- ""
        done
    } | sanitize_text > "$STAGE_DIR/hardware/ioreg_graphics.txt"

    {
        for cls in AppleHDAController IO80211Controller AirPort_BrcmNIC IOBluetoothHostController; do
            print -r -- "=== ioreg class: $cls ==="
            /usr/sbin/ioreg -l -w0 -c "$cls" -r 2>&1 || true
            print -r -- ""
        done
    } | sanitize_text > "$STAGE_DIR/hardware/ioreg_audio_net.txt"

    {
        for cls in AppleSEPManager AppleUSBiBridge IOBufferCopyController AppleKeyStore AppleCredentialManager AppleANS2Controller AppleEffaceableNOR AppleEffaceableStorage AppleAPFSContainer BridgeAudioController BridgeAudioCommunication; do
            print -r -- "=== ioreg class: $cls ==="
            /usr/sbin/ioreg -l -w0 -c "$cls" -r 2>&1 || true
            print -r -- ""
        done
    } | sanitize_text > "$STAGE_DIR/hardware/ioreg_t2_bridge.txt"

    record_section "hardware" "ok" "real_model=$real_model reported=$reported_model"
}

collect_system_state() {
    log_msg "Collecting OS, security, disk, kext, and NVRAM state..."
    /bin/mkdir -p "$STAGE_DIR/system"

    {
        print -r -- "=== Timestamp (UTC) ==="
        /bin/date -u
        print -r -- ""
        print -r -- "=== sw_vers & uname ==="
        /usr/bin/sw_vers 2>&1 || true
        /usr/bin/uname -a 2>&1 || true
        /usr/bin/uptime 2>&1 || true
        print -r -- ""
        print -r -- "=== SIP, Authenticated Root, FileVault, Gatekeeper ==="
        /usr/bin/csrutil status 2>&1 || true
        /usr/bin/csrutil authenticated-root status 2>&1 || true
        /usr/bin/fdesetup status 2>&1 || true
        /usr/sbin/spctl --status 2>&1 || true
        print -r -- ""
        print -r -- "=== Boot Args & Security NVRAM ==="
        print -r -- "boot-args:         $(nvram_get_clean "7C436110-AB2A-4BBB-A880-FE41995C9F82:boot-args" || echo "(not set)")"
        print -r -- "csr-active-config: $(nvram_get_clean "7C436110-AB2A-4BBB-A880-FE41995C9F82:csr-active-config" || echo "(not set)")"
        print -r -- "BridgePatcher-Settings: $(patcher_nvram_get Settings || echo "(not set)")"
        print -r -- ""
        print -r -- "=== Power Management (pmset -g) ==="
        /usr/bin/pmset -g 2>&1 || true
        print -r -- ""
        print -r -- "=== Power Assertions ==="
        if [[ -x /usr/bin/iconv ]]; then
            /usr/bin/pmset -g assertions 2>&1 | /usr/bin/iconv -c -f UTF-8 -t UTF-8 || true
        else
            /usr/bin/pmset -g assertions 2>&1 || true
        fi
    } | sanitize_text > "$STAGE_DIR/system/os_and_security.txt"

    /usr/sbin/nvram -p 2>&1 | sanitize_text > "$STAGE_DIR/system/nvram.txt" || true

    {
        print -r -- "=== diskutil list ==="
        /usr/sbin/diskutil list 2>&1 || true
        print -r -- ""
        print -r -- "=== diskutil apfs list ==="
        /usr/sbin/diskutil apfs list 2>&1 || true
        print -r -- ""
        print -r -- "=== APFS Snapshots on / ==="
        /usr/sbin/diskutil apfs listSnapshots / 2>&1 || true
        print -r -- ""
        print -r -- "=== mount ==="
        /sbin/mount 2>&1 || true
        print -r -- ""
        print -r -- "=== df -h ==="
        /bin/df -h 2>&1 || true
    } | sanitize_text > "$STAGE_DIR/system/disks_and_apfs.txt"

    {
        print -r -- "=== Loaded Kexts ==="
        if /usr/bin/kmutil showloaded --no-kernel-components >/dev/null 2>&1; then
            /usr/bin/kmutil showloaded --no-kernel-components 2>&1 || true
        elif [[ -x "/usr/sbin/kextstat" ]]; then
            /usr/sbin/kextstat -l 2>&1 || true
        else
            print -r -- "Neither kmutil nor kextstat available"
        fi
        print -r -- ""
        print -r -- "=== /Library/Extensions ==="
        /bin/ls -la /Library/Extensions 2>&1 || true
        print -r -- ""
        print -r -- "=== /Library/StagedExtensions ==="
        /bin/ls -la /Library/StagedExtensions 2>&1 || true
    } | sanitize_text > "$STAGE_DIR/system/kexts_and_extensions.txt"

    {
        print -r -- "=== /Library/LaunchDaemons ==="
        /bin/ls -la /Library/LaunchDaemons 2>&1 || true
        print -r -- ""
        print -r -- "=== /Library/LaunchAgents ==="
        /bin/ls -la /Library/LaunchAgents 2>&1 || true
        print -r -- ""
        print -r -- "=== ~/Library/LaunchAgents ==="
        /bin/ls -la "$REAL_HOME/Library/LaunchAgents" 2>&1 || true
        print -r -- ""
        print -r -- "=== /Library/PrivilegedHelperTools ==="
        /bin/ls -la /Library/PrivilegedHelperTools 2>&1 || true
    } | sanitize_text > "$STAGE_DIR/system/launch_items.txt"

    if [[ -s "$WORK_DIR/privileged/dmesg.raw" ]]; then
        sanitize_text < "$WORK_DIR/privileged/dmesg.raw" > "$STAGE_DIR/system/dmesg.txt"
    else
        print -r -- "dmesg skipped (requires admin elevation)" > "$STAGE_DIR/system/dmesg.txt"
    fi

    collect_t2_arv_status

    record_section "system" "ok" "elevated=$ELEVATED"
}

collect_t2_arv_status() {
    local t2_guid="94B73556-2197-4702-82A8-3E1337DAFBFB"
    local hw_model bridge_model sec_policy ap_ecid_val be

    hw_model="$(nvram_get_clean "${t2_guid}:HardwareModel" || echo "(not set)")"
    bridge_model="$(nvram_get_clean "${t2_guid}:BridgeOSHardwareModel" || echo "(not set)")"
    sec_policy="$(nvram_get_raw_value "${t2_guid}:AppleSecureBootPolicy" || echo "(not set)")"
    case "$sec_policy" in
        "%00"|"%00%00%00%00"|"0") sec_policy="0 ($sec_policy)" ;;
        "%01"|"%01%00%00%00"|"1") sec_policy="1 ($sec_policy)" ;;
        "%02"|"%02%00%00%00"|"2") sec_policy="2 ($sec_policy)" ;;
    esac
    if ap_ecid_val="$(nvram_get_raw_value "${t2_guid}:ApECID" 2>/dev/null)" && [[ -n "$ap_ecid_val" ]]; then
        if [[ $REDACT_IDENTIFIERS -eq 1 ]]; then
            ap_ecid_val="present ([REDACTED])"
        fi
    else
        ap_ecid_val="(not set)"
    fi

    {
        print -r -- "=== T2 Secure Boot & HardwareModel NVRAM (${t2_guid}) ==="
        print -r -- "HardwareModel:         $hw_model"
        print -r -- "BridgeOSHardwareModel: $bridge_model"
        print -r -- "AppleSecureBootPolicy: $sec_policy"
        print -r -- "ApECID:                $ap_ecid_val"
        print -r -- ""
        print -r -- "=== IODeviceTree:/chosen (ARV & Boot) ==="
        /usr/sbin/ioreg -l -w0 -p IODeviceTree -r -n chosen -d 1 2>&1 | /usr/bin/grep -v '"IOProgressBackbuffer"' || true
        print -r -- ""
        print -r -- "=== IODeviceTree:/efi/platform (Coprocessor & DataHub) ==="
        local efi_plat_out coproc_line
        efi_plat_out="$(/usr/sbin/ioreg -l -w0 -p IODeviceTree -r -n platform -d 1 2>&1 || true)"
        coproc_line="$(print -r -- "$efi_plat_out" | LC_ALL=C /usr/bin/awk -F'= ' '/"apple-coprocessor-version"/ {print $2; exit}' | /usr/bin/tr -d ' \t\r' || true)"
        print -r -- "apple-coprocessor-version: ${coproc_line:-(missing)}"
        print -r -- "$efi_plat_out"
        print -r -- ""
        print -r -- "=== Live Preboot OS.dmg.root_hash.*.im4m Manifests ==="
        local pb_dir pb_uuid pver pbuild pb_found=0
        typeset -a pb_im4ms=()
        for pb_dir in /System/Volumes/Preboot/*(/N); do
            [[ -d "$pb_dir/usr/standalone" || -d "$pb_dir/System/Library/CoreServices" ]] || continue
            pb_uuid="${pb_dir:t}"
            pver="$(plist_read_key "$pb_dir/System/Library/CoreServices/SystemVersion.plist" "ProductVersion" || echo "unknown")"
            pbuild="$(plist_read_key "$pb_dir/System/Library/CoreServices/SystemVersion.plist" "ProductBuildVersion" || echo "?")"
            print -r -- "--- Preboot Volume: ${pb_uuid} (macOS ${pver} ${pbuild}) ---"
            pb_im4ms=("$pb_dir"/usr/standalone/OS.dmg.root_hash.*.im4m(N))
            if (( ${#pb_im4ms} > 0 )); then
                /bin/ls -la "${pb_im4ms[@]}" 2>&1 || true
            else
                print -r -- "  (none)"
            fi
            pb_found=1
        done
        if [[ $pb_found -eq 0 ]]; then
            print -r -- "None found under /System/Volumes/Preboot/*"
        fi
        print -r -- ""
        if [[ -s "$WORK_DIR/privileged/all_preboot.txt" ]]; then
            print -r -- "=== All APFS Preboot Volumes (Read-Only Scan) ==="
            /bin/cat "$WORK_DIR/privileged/all_preboot.txt"
            print -r -- ""
        fi
        print -r -- "=== NVRAM aapl,panic-info ==="
        if /usr/sbin/nvram "7C436110-AB2A-4BBB-A880-FE41995C9F82:aapl,panic-info" >/dev/null 2>&1; then
            print -r -- "aapl,panic-info: present (see system/aapl_panic_info.txt)"
        else
            print -r -- "aapl,panic-info: (not set)"
        fi
        print -r -- ""
        print -r -- "=== Read-Only boot.efi SBGMFNS Pattern Check ==="
        scan_boot_efi_sbgmfns "/System/Library/CoreServices/boot.efi"
        for be in /System/Volumes/Preboot/*/System/Library/CoreServices/boot.efi(N); do
            scan_boot_efi_sbgmfns "$be"
        done
        print -r -- ""
        print -r -- "=== Preboot Down-Level Cryptexes ==="
        local dl_dir dl_found=0
        typeset -a dl_entries=()
        for dl_dir in /System/Volumes/Preboot/*/downlevel/current(/N); do
            dl_entries=("$dl_dir"/*(N))
            print -r -- "--- Down-Level Preboot: ${dl_dir:h:h:t} ---"
            if (( ${#dl_entries} > 0 )); then
                /bin/ls -la "${dl_entries[@]}" 2>&1 || true
            else
                print -r -- "  (empty)"
            fi
            dl_found=1
        done
        if [[ $dl_found -eq 0 ]]; then
            print -r -- "(none)"
        fi
        print -r -- ""
        print -r -- "=== T2 Local Wi-Fi Firmware Staging ==="
        local wifi_fw_root="/usr/local/share/firmware/wifi"
        local wifi_chip_dir wifi_chip_count wifi_fw_found=0
        if [[ -d "$wifi_fw_root" ]]; then
            for wifi_chip_dir in "$wifi_fw_root"/C-4355__*(/N) "$wifi_fw_root"/C-4377__*(/N); do
                [[ -d "$wifi_chip_dir" ]] || continue
                wifi_chip_count="$(/bin/ls -1 "$wifi_chip_dir" 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
                print -r -- "${wifi_chip_dir:t}: ${wifi_chip_count} file(s)"
                wifi_fw_found=1
            done
            if [[ $wifi_fw_found -eq 0 ]]; then
                print -r -- "wifi_dir_present_no_t2_chips"
            fi
        else
            print -r -- "(not staged: $wifi_fw_root missing)"
        fi
        local wlan_loaded
        wlan_loaded="$(/usr/sbin/kextstat 2>/dev/null | /usr/bin/grep -E 'T2TahoeFixup|T2WLANHashstore|T2WLANInjector|AppleBCMWLANCore' || true)"
        if [[ -n "$wlan_loaded" ]]; then
            print -r -- "$wlan_loaded"
        fi
    } | sanitize_text > "$STAGE_DIR/system/t2_arv_status.txt"

    local panic_raw
    panic_raw="$(nvram_get_raw_value "7C436110-AB2A-4BBB-A880-FE41995C9F82:aapl,panic-info" || echo "")"
    if [[ -n "$panic_raw" ]]; then
        {
            print -r -- "=== NVRAM aapl,panic-info ==="
            if [[ -x "/usr/bin/perl" ]]; then
                print -rn -- "$panic_raw" | /usr/bin/perl -e '
                    use strict; use warnings;
                    local $/; my $in = <STDIN>;
                    $in =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;
                    my $ok = eval { require Compress::Zlib; 1 };
                    if ($ok) {
                        for (my $off = 0; $off < length($in) - 2 && $off < 256; $off++) {
                            if (substr($in, $off, 1) eq "\x78") {
                                my $out = Compress::Zlib::uncompress(substr($in, $off));
                                if (defined $out && length($out) > 0) {
                                    print $out, "\n";
                                    exit 0;
                                }
                            }
                        }
                    }
                    $in =~ s/[^\x20-\x7e\r\n\t]/./g;
                    print $in, "\n";
                ' 2>&1 || print -r -- "$panic_raw"
            else
                print -r -- "$panic_raw"
            fi
        } | sanitize_text > "$STAGE_DIR/system/aapl_panic_info.txt"
    fi
}

# Newest patcher logs in a home folder: BridgePatcher's own, then those of legacy installs
# (before the rename) and of Dortania's app, which T2 users sometimes run side by side.
patcher_logs_in_home() {
    local home="$1"
    print -rl -- \
        "$home"/Library/Logs/albert-mueller/BridgePatcher/BridgePatcher_*.log(N.om[1,10]) \
        "$home"/Library/Logs/albert-mueller/OpenCore-Patcher-T2/*.log(N.om[1,5]) \
        "$home"/Library/Logs/Dortania/OpenCore-Patcher*.log(N.om[1,5])
}

# Copies a patcher settings plist (ours, or the one of legacy installs) as sanitized XML
copy_settings_plist() {
    local src="$1"
    local dst="$2"
    [[ -f "$src" ]] || return 1
    local tmp_xml="$WORK_DIR/settings.${RANDOM}.xml"
    /usr/bin/plutil -convert xml1 -o "$tmp_xml" "$src" 2>/dev/null || return 1
    sanitize_plist_xml < "$tmp_xml" | sanitize_text > "$dst"
    /bin/rm -f "$tmp_xml"
}

collect_patcher_state() {
    log_msg "Collecting patcher state, root patch manifest, KDKs, and patcher logs..."
    /bin/mkdir -p "$STAGE_DIR/patcher/logs"

    local manifest_info manifest_path
    manifest_info="$(root_patch_manifest_of "" || echo "")"
    manifest_path="${manifest_info%%$'\t'*}"

    {
        print -r -- "=== Booted OpenCore / BridgePatcher NVRAM ==="
        print -r -- "BridgePatcher-Version:  $(patcher_nvram_get Version || echo "(not set)")"
        print -r -- "BridgePatcher-Model:    $(patcher_nvram_get Model || echo "(not set)")"
        print -r -- "BridgePatcher-Settings: $(patcher_nvram_get Settings || echo "(not set)")"
        print -r -- "opencore-version:       $(nvram_get_clean "${PATCHER_NVRAM_GUID}:opencore-version" || echo "(not set)")"
        print -r -- "oem-product:            $(nvram_get_clean "${PATCHER_NVRAM_GUID}:oem-product" || echo "(not set)")"
        print -r -- "oem-board:              $(nvram_get_clean "${PATCHER_NVRAM_GUID}:oem-board" || echo "(not set)")"
        print -r -- "boot-path:              $(nvram_get_clean "${PATCHER_NVRAM_GUID}:boot-path" || echo "(not set)")"
        print -r -- ""
        print -r -- "=== Installed Patcher App Bundles ==="
        local app_path aver abuild
        for app_path in \
            "/Applications/BridgePatcher.app" \
            "$REAL_HOME/Applications/BridgePatcher.app" \
            "$APP_INSTALL_DIRECTORY/BridgePatcher.app" \
            "/Applications/OpenCore-Patcher-T2.app" \
            "$LEGACY_APP_INSTALL_DIRECTORY/OpenCore-Patcher-T2.app" \
            "/Applications/OpenCore-Patcher.app" \
            "$LEGACY_DORTANIA_INSTALL_DIRECTORY/OpenCore-Patcher.app"
        do
            if [[ -d "$app_path" ]]; then
                aver="$(plist_read_key "$app_path/Contents/Info.plist" "CFBundleShortVersionString" || echo "unknown")"
                abuild="$(plist_read_key "$app_path/Contents/Info.plist" "CFBundleVersion" || echo "unknown")"
                print -r -- "  $app_path -> $aver ($abuild)"
            fi
        done
        print -r -- ""
        print -r -- "=== Root patch manifest ==="
        if [[ -n "$manifest_path" ]]; then
            print -r -- "$manifest_path"
            /usr/bin/plutil -p "$manifest_path" 2>&1 || true
        else
            print -r -- "Not present (root patches not applied or volume sealed)"
        fi
        print -r -- ""
        print -r -- "=== /Library/Developer/KDKs ==="
        /bin/ls -la /Library/Developer/KDKs 2>&1 || true
        local d
        for d in "$APP_INSTALL_DIRECTORY" "$LEGACY_APP_INSTALL_DIRECTORY" "$LEGACY_DORTANIA_INSTALL_DIRECTORY" \
                 "$METALLIB_INSTALL_PATH" "$LEGACY_DORTANIA_INSTALL_DIRECTORY/MetallibSupportPkg"; do
            [[ -e "$d" ]] || continue
            print -r -- ""
            print -r -- "=== $d ==="
            /bin/ls -la "$d" 2>&1 || true
        done
    } | sanitize_text > "$STAGE_DIR/patcher/patcher_state.txt"

    if [[ -n "$manifest_path" ]]; then
        /usr/bin/plutil -convert xml1 -o "$STAGE_DIR/patcher/root_patch_manifest.plist" "$manifest_path" 2>/dev/null || true
    fi

    copy_settings_plist "$SETTINGS_PLIST" "$STAGE_DIR/patcher/global_settings.plist" ||
        copy_settings_plist "$LEGACY_SETTINGS_PLIST" "$STAGE_DIR/patcher/global_settings_legacy.plist" || true

    typeset -U app_logs
    app_logs=(
        ${(f)"$(patcher_logs_in_home "$REAL_HOME")"}
        /Users/Shared/BridgePatcher_*.log(N.om[1,5])
    )
    local lf
    for lf in "${app_logs[@]}"; do
        [[ -f "$lf" && -r "$lf" ]] || continue
        sanitize_text < "$lf" > "$STAGE_DIR/patcher/logs/${lf:t}"
        ((APP_LOG_COUNT++))
    done

    record_section "patcher" "ok" "$APP_LOG_COUNT patcher logs"
}

collect_efi() {
    log_msg "Collecting sanitized EFI configurations and OpenCore boot logs..."
    /bin/mkdir -p "$STAGE_DIR/efi"

    typeset -A captured_devs
    if [[ -d "$WORK_DIR/privileged/efi" ]]; then
        local subdir ocl dev_name
        for subdir in "$WORK_DIR/privileged/efi"/*(/N); do
            /bin/cp -R "$subdir" "$STAGE_DIR/efi/${subdir:t}" 2>/dev/null || true
            dev_name="${subdir:t}"
            dev_name="${dev_name#esp_}"
            dev_name="${dev_name#boot_}"
            captured_devs[$dev_name]=1
            [[ -f "$subdir/inventory.txt" ]] && ((EFI_COUNT++))
            for ocl in "$subdir"/opencore-*.txt "$subdir"/Lilu_*.txt; do
                [[ -f "$ocl" ]] && ((OC_LOG_COUNT++))
            done
        done
    fi
    if [[ -f "$WORK_DIR/privileged/efi_discovery.txt" ]]; then
        sanitize_text < "$WORK_DIR/privileged/efi_discovery.txt" > "$STAGE_DIR/efi/efi_discovery.txt"
    else
        local unpriv_bp unpriv_uuid unpriv_dev
        unpriv_bp="$(nvram_get_clean "${PATCHER_NVRAM_GUID}:boot-path" || true)"
        unpriv_uuid="$(extract_boot_path_gpt_uuid "$unpriv_bp" || true)"
        unpriv_dev=""
        [[ -n "$unpriv_uuid" ]] && unpriv_dev="$(resolve_boot_path_device "$unpriv_uuid" || true)"
        {
            print -r -- "Admin elevation not active; scanning already-mounted volumes and --efi paths only."
            /usr/sbin/diskutil list 2>/dev/null | /usr/bin/grep -E "EFI" || true
            if [[ -n "$unpriv_dev" ]]; then
                print -r -- "Booted OpenCore partition (boot-path): ${unpriv_dev} (requires admin elevation if unmounted)"
            fi
        } > "$STAGE_DIR/efi/efi_discovery.txt"
    fi

    local idx=0 efi_p
    for efi_p in "${EXTRA_EFIS[@]}"; do
        ((idx++))
        if [[ -d "$efi_p" ]]; then
            local clean_efi_tag
            clean_efi_tag="$(print -r -- "${efi_p:t}" | /usr/bin/tr -cd 'A-Za-z0-9._-')"
            capture_efi_tree_from "$efi_p" "explicit_${idx}_${clean_efi_tag:-efi}" "$STAGE_DIR/efi" || true
            print -r -- "Explicit --efi path inspected: $(sanitize_string "$efi_p")" >> "$STAGE_DIR/efi/efi_discovery.txt"
        else
            log_warn "Specified --efi path not found: $efi_p"
        fi
    done

    # Scan mounted volumes not already captured via privileged GPT EFI pass (e.g. MBR USBs or unprivileged runs)
    local vol v_idx=0 vol_dev tag
    for vol in /Volumes/*; do
        [[ -d "$vol" ]] || continue
        if [[ -d "$vol/EFI/OC" || -n "$(print -r -- "$vol"/opencore-*.txt(N) "$vol"/EFI/OC/opencore-*.txt(N))" ]]; then
            vol_dev="$(/usr/sbin/diskutil info "$vol" 2>/dev/null | LC_ALL=C /usr/bin/awk -F': *' '/Device Identifier:/ {print $2; exit}')"
            if [[ -n "$vol_dev" && -n "${captured_devs[$vol_dev]:-}" ]]; then
                continue
            fi
            ((v_idx++))
            tag="vol_${v_idx}_$(print -r -- "${vol:t}" | /usr/bin/tr -cd 'A-Za-z0-9._-')"
            if capture_efi_tree_from "$vol" "$tag" "$STAGE_DIR/efi" "$vol_dev"; then
                local mtag=""
                query_disk_metadata "${vol_dev:-$vol}" && [[ -n "$EFI_META_TAG" ]] && mtag=" [${EFI_META_TAG}]"
                print -r -- "Mounted volume ${vol_dev:-unknown}${mtag}: captured from $(sanitize_string "$vol")" >> "$STAGE_DIR/efi/efi_discovery.txt"
            fi
        fi
    done

    if [[ -d "/EFI/OC" ]]; then
        capture_efi_tree_from "/" "root_efi" "$STAGE_DIR/efi" || true
    fi

    record_section "efi" "ok" "$EFI_COUNT EFI trees, $OC_LOG_COUNT OpenCore/Lilu logs"
}

collect_crash_and_var_logs() {
    log_msg "Collecting kernel panics, crash reports, and /var/log files..."
    /bin/mkdir -p "$STAGE_DIR/logs/diagnostic_reports" "$STAGE_DIR/logs/var_log"

    typeset -A seen_diag
    local df base safe_base

    if [[ -d "$WORK_DIR/privileged/diagnostic_reports" ]]; then
        for df in "$WORK_DIR/privileged/diagnostic_reports"/*(N.); do
            base="${df:t}"
            seen_diag[$base]=1
            safe_base="$(sanitize_filename "$base")"
            sanitize_text < "$df" > "$STAGE_DIR/logs/diagnostic_reports/$safe_base"
            ((PANIC_COUNT++))
        done
    fi

    typeset -a diag_sources=(
        /Library/Logs/DiagnosticReports/*.panic(N.om[1,25])
        /Library/Logs/DiagnosticReports/*.gpuRestart(N.om[1,15])
        /Library/Logs/DiagnosticReports/*Bridge*(N.om[1,20])
        /Library/Logs/DiagnosticReports/*SEP*(N.om[1,20])
        /Library/Logs/DiagnosticReports/*.ips(N.om[1,40])
        /Library/Logs/DiagnosticReports/*.crash(N.om[1,25])
        /Library/Logs/DiagnosticReports/*.diag(N.om[1,15])
        "$REAL_HOME/Library/Logs/DiagnosticReports"/*BridgePatcher*(N.om[1,15])
        "$REAL_HOME/Library/Logs/DiagnosticReports"/*OpenCore*(N.om[1,15])
        "$REAL_HOME/Library/Logs/DiagnosticReports"/*WindowServer*(N.om[1,10])
        "$REAL_HOME/Library/Logs/DiagnosticReports"/*.ips(N.om[1,20])
        "$REAL_HOME/Library/Logs/DiagnosticReports"/*.crash(N.om[1,15])
    )
    for df in "${diag_sources[@]}"; do
        [[ -f "$df" && -r "$df" ]] || continue
        base="${df:t}"
        [[ -n "${seen_diag[$base]:-}" ]] && continue
        seen_diag[$base]=1
        safe_base="$(sanitize_filename "$base")"
        sanitize_text < "$df" > "$STAGE_DIR/logs/diagnostic_reports/$safe_base"
        ((PANIC_COUNT++))
    done

    typeset -A seen_var
    if [[ -d "$WORK_DIR/privileged/var_log" ]]; then
        for df in "$WORK_DIR/privileged/var_log"/*(N.); do
            base="${df:t}"
            seen_var[$base]=1
            sanitize_text < "$df" > "$STAGE_DIR/logs/var_log/$base"
            ((VAR_LOG_COUNT++))
        done
    fi

    local lf
    for lf in /private/var/log/install.log /private/var/log/system.log /private/var/log/wifi.log /private/var/log/fsck_apfs.log /private/var/log/fsck_hfs.log; do
        [[ -f "$lf" && -r "$lf" ]] || continue
        base="${lf:t}"
        [[ -n "${seen_var[$base]:-}" ]] && continue
        seen_var[$base]=1
        /usr/bin/tail -n 25000 "$lf" 2>/dev/null | sanitize_text > "$STAGE_DIR/logs/var_log/$base"
        ((VAR_LOG_COUNT++))
    done

    record_section "diagnostic_and_var_logs" "ok" "$PANIC_COUNT diagnostic reports, $VAR_LOG_COUNT var_log files"
}

collect_unified_logs() {
    if [[ $INCLUDE_UNIFIED_LOG -eq 0 ]]; then
        log_msg "Unified log capture skipped (--no-unified-log)."
        record_section "unified_logs" "skipped" "disabled via --no-unified-log"
        return 0
    fi

    if [[ ! -x "/usr/bin/log" ]]; then
        log_warn "/usr/bin/log not available in this environment; skipping unified logs."
        record_section "unified_logs" "skipped" "/usr/bin/log unavailable"
        return 0
    fi

    /bin/mkdir -p "$STAGE_DIR/logs/unified_filtered" "$STAGE_DIR/logs/unified_full"

    # Cap boot-level kernel window at 24h on long-uptime Macs
    local -a boot_win_args=(--last boot)
    local boot_sec now_sec age_sec
    boot_sec="$(/usr/sbin/sysctl -n kern.boottime 2>/dev/null | LC_ALL=C /usr/bin/awk -F'sec = |,' '{print $2}')"
    now_sec="$(/bin/date +%s)"
    if [[ "$boot_sec" == <-> && "$now_sec" == <-> ]]; then
        age_sec=$(( now_sec - boot_sec ))
        if [[ $age_sec -gt 86400 ]]; then
            boot_win_args=(--last 24h)
        fi
    fi

    local -a full_win_args=()
    if [[ "$LOG_WINDOW" == "boot" ]]; then
        full_win_args=("${boot_win_args[@]}")
    else
        full_win_args=(--last "$LOG_WINDOW")
    fi

    # Pass 1: Full-boot kernel log (indexed by process == "kernel", captures early boot + drivers)
    log_msg "Collecting macOS Unified Logs [1/3]: full-boot kernel log (${boot_win_args[*]})..."
    local kernel_boot_log="$STAGE_DIR/logs/unified_filtered/kernel_full_boot.log"
    /usr/bin/log show "${boot_win_args[@]}" --style compact --color none \
        --predicate 'process == "kernel"' \
        2>&1 | sanitize_text > "$kernel_boot_log" || true

    # Pass 2: Full unfiltered unified log for the selected window (default 3h)
    log_msg "Collecting macOS Unified Logs [2/3]: full unfiltered log (${full_win_args[*]})..."
    local full_log="$STAGE_DIR/logs/unified_full/unified_boot_full.log"
    /usr/bin/log show "${full_win_args[@]}" --style compact --color none \
        2>&1 | sanitize_text > "$full_log" || true

    # Pass 3: Single local awk pass splitting subsystem slices out of captured logs (zero extra datastore scans)
    log_msg "Collecting macOS Unified Logs [3/3]: generating subsystem slices..."
    local f_kern="$STAGE_DIR/logs/unified_filtered/kernel_and_kexts.log"
    local f_gfx="$STAGE_DIR/logs/unified_filtered/graphics_and_metal.log"
    local f_io="$STAGE_DIR/logs/unified_filtered/hardware_io.log"
    local f_patcher="$STAGE_DIR/logs/unified_filtered/patcher_and_installer.log"
    local f_t2="$STAGE_DIR/logs/unified_filtered/t2_sep_bridge.log"
    local f_msu="$STAGE_DIR/logs/unified_filtered/installer_and_msu.log"
    : > "$f_kern"
    : > "$f_gfx"
    : > "$f_io"
    : > "$f_patcher"
    : > "$f_t2"
    : > "$f_msu"

    LC_ALL=C /usr/bin/awk \
        -v fk="$f_kern" -v fg="$f_gfx" -v fi="$f_io" -v fo="$f_patcher" -v ft="$f_t2" -v fm="$f_msu" '
    {
        low = tolower($0)
        if (index(low, "kernel[") > 0 || index(low, "kextd[") > 0 || index(low, "kmutil[") > 0 ||
            index(low, "amfid[") > 0 || index(low, "com.apple.kext") > 0 || index(low, "amfi") > 0 ||
            index(low, "sandbox") > 0 || index(low, "lilu") > 0 || index(low, "whatevergreen") > 0 ||
            index(low, "opencore") > 0) {
            print $0 >> fk
        }
        if (index(low, "windowserver[") > 0 || index(low, "skylight") > 0 || index(low, "metal") > 0 ||
            index(low, "coredisplay") > 0 || index(low, "gpu") > 0 || index(low, "radeon") > 0 ||
            index(low, "nvda") > 0 || index(low, "intelframebuffer") > 0 || index(low, "agdc") > 0) {
            print $0 >> fg
        }
        if (index(low, "wifi") > 0 || index(low, "airport") > 0 || index(low, "bluetooth") > 0 ||
            index(low, "coreaudio") > 0 || index(low, "io80211") > 0 || index(low, "applesep") > 0 ||
            index(low, "bridge") > 0 || index(low, "nvme") > 0 || index(low, "thunderbolt") > 0 ||
            index(low, "usb") > 0 || index(low, "hda") > 0) {
            print $0 >> fi
        }
        if (index(low, "opencore") > 0 || index(low, "bridgepatcher") > 0 || index(low, "installer[") > 0 ||
            index(low, "softwareupdated[") > 0 || index(low, "osinstallersetupd[") > 0 ||
            index(low, "installd[") > 0 || index(low, "kdk") > 0 || index(low, "metallib") > 0) {
            print $0 >> fo
        }
        if (index(low, "applesep") > 0 || index(low, "applekeystore") > 0 || index(low, "keybag") > 0 ||
            index(low, "sepos") > 0 || index(low, "ibridge") > 0 || index(low, "bridgeos") > 0 ||
            index(low, "bridgeaudio") > 0) {
            print $0 >> ft
        }
        if (index(low, "mobilesoftwareupdate") > 0 || index(low, "updatebrainservice") > 0 ||
            index(low, "osinstallersetupd") > 0 || index(low, "amauthinstall") > 0 ||
            index(low, "softwareupdated") > 0 || index(low, "update assistant") > 0 ||
            index(low, "activationlock") > 0 || index(low, "activation lock") > 0 ||
            index(low, "bridgeosupdate") > 0 || index(low, "msu_run_update") > 0 ||
            index(low, "tatsu") > 0 || index(low, "personaliz") > 0 ||
            index(low, "authenticated-root") > 0 || index(low, "secureroot") > 0) {
            print $0 >> fm
        }
    }' "$kernel_boot_log" "$full_log" 2>/dev/null || true

    local full_bytes kern_bytes full_parts=1 chunk_limit_bytes
    full_bytes="$(/usr/bin/stat -f%z "$full_log" 2>/dev/null || echo 0)"
    kern_bytes="$(/usr/bin/stat -f%z "$kernel_boot_log" 2>/dev/null || echo 0)"
    chunk_limit_bytes=$(( UNIFIED_LOG_CHUNK_MB * 1024 * 1024 ))
    if [[ "$full_bytes" == <-> && $full_bytes -gt $chunk_limit_bytes ]]; then
        log_msg "Splitting full unified log ($(( full_bytes / 1048576 )) MB) into ${UNIFIED_LOG_CHUNK_MB} MB parts..."
        full_parts="$(chunk_unified_full_log "$full_log" "$UNIFIED_LOG_CHUNK_MB" || echo 1)"
    fi
    if (( full_parts > 1 )); then
        record_section "unified_logs" "ok" "kernel=${boot_win_args[*]} (${kern_bytes}B) full=${full_win_args[*]} (${full_bytes}B, ${full_parts} parts)"
    else
        record_section "unified_logs" "ok" "kernel=${boot_win_args[*]} (${kern_bytes}B) full=${full_win_args[*]} (${full_bytes}B)"
    fi
}

collect_t2_boot_signals() {
    local out="$STAGE_DIR/system/t2_boot_signals.txt"
    local -a sources=()
    [[ -s "$STAGE_DIR/system/dmesg.txt" ]] && sources+=("$STAGE_DIR/system/dmesg.txt")
    [[ -s "$STAGE_DIR/logs/unified_filtered/kernel_full_boot.log" ]] && sources+=("$STAGE_DIR/logs/unified_filtered/kernel_full_boot.log")
    (( ${#sources} > 0 )) || return 0
    /usr/bin/grep -hEi \
        "AppleKeyStore|_sep_enabled|fv_unwrap_media_key|AppleCredentialManager|eosDeviceType|apfs_keybag|EFFACER_service|AppleSEPManager|T2TahoeFixup|t2fixup|AppleImage4|Need authenticator|ENEEDAUTH|root_hash|EB\.RH\.LRH|apple-coprocessor-version" \
        "${sources[@]}" 2>/dev/null | /usr/bin/head -n 2000 | sanitize_text > "$out" || true
}

collect_installer_stage_state() {
    log_msg "Collecting Stage 1 / Stage 2 macOS Installer & Update Assistant diagnostics..."
    /bin/mkdir -p "$STAGE_DIR/installer/install_data_files"

    # 1. OTA / Installer NVRAM keys
    {
        print -r -- "=== Installer & OTA NVRAM Variables ==="
        /usr/sbin/nvram -p 2>/dev/null | LC_ALL=C /usr/bin/grep -Ei '^(efi-boot-next|efi-boot-device|install-product-url|ota-|msu-|BridgeOS|boot-args|csr-active-config|.*:ota-|.*:msu-|.*:install-product-url|.*:BridgeOS)' || print -r -- "(none matched)"
    } | sanitize_text > "$STAGE_DIR/installer/installer_nvram.txt"

    # 2. Live RecoveryOS /var/log/install.log snapshot
    if [[ $IS_RECOVERY -eq 1 && -f "/var/log/install.log" && -r "/var/log/install.log" ]]; then
        /usr/bin/tail -n 25000 "/var/log/install.log" 2>/dev/null | sanitize_text > "$STAGE_DIR/installer/recovery_install.log" || true
        ((INSTALLER_LOG_COUNT++))
    fi

    # 3. Inspect Stage 1/2 macOS Install Data directories (metadata & small logs/plists only; never copy DMGs/PKGs)
    local -a install_dirs=()
    [[ -d "/macOS Install Data" ]] && install_dirs+=("/macOS Install Data")
    [[ -d "/System/Volumes/Data/macOS Install Data" ]] && install_dirs+=("/System/Volumes/Data/macOS Install Data")
    local vol_cand
    for vol_cand in /Volumes/*(/N); do
        [[ -d "$vol_cand/macOS Install Data" ]] && install_dirs+=("$vol_cand/macOS Install Data")
    done
    if [[ -n "$TARGET_VOL" && -d "$TARGET_VOL" ]]; then
        resolve_apfs_volume_pair "$TARGET_VOL"
        [[ -d "$RESOLVED_SYS_ROOT/macOS Install Data" ]] && install_dirs+=("$RESOLVED_SYS_ROOT/macOS Install Data")
        [[ -d "$RESOLVED_DATA_ROOT/macOS Install Data" ]] && install_dirs+=("$RESOLVED_DATA_ROOT/macOS Install Data")
    fi
    typeset -U install_dirs

    local max_copy=$(( 2 * 1024 * 1024 ))
    {
        print -r -- "=== macOS Install Data Inventory ==="
        if (( ${#install_dirs} == 0 )); then
            print -r -- "No 'macOS Install Data' directories found on mounted volumes."
        else
            local idir tag idx=0 f fsize rel safe_rel
            for idir in "${install_dirs[@]}"; do
                [[ -d "$idir" ]] || continue
                ((idx++))
                INSTALLER_STAGE_DATA_FOUND=1
                tag="install_data_${idx}"
                print -r -- ""
                print -r -- "--- [$tag] $idir ---"
                /usr/bin/find "$idir" -maxdepth 4 -ls 2>&1 || true

                # Copy sanitized small metadata/log/plist files (<= 2 MB)
                local -a small_files=()
                small_files=(${(f)"$(/usr/bin/find "$idir" -maxdepth 4 -type f \( -name "*.log" -o -name "*.plist" -o -name "*.txt" -o -name "*.json" \) 2>/dev/null | /usr/bin/head -n 40)"})
                for f in "${small_files[@]}"; do
                    [[ -f "$f" && ! -L "$f" && -r "$f" ]] || continue
                    fsize="$(/usr/bin/stat -f%z "$f" 2>/dev/null || echo 0)"
                    [[ "$fsize" == <-> && $fsize -le $max_copy ]] || continue
                    rel="${f#$idir/}"
                    safe_rel="$(print -r -- "${tag}_${rel//\//__}" | /usr/bin/tr -cd 'A-Za-z0-9._-')"
                    if [[ "$f" == *.plist ]]; then
                        if /usr/bin/plutil -convert xml1 -o - "$f" 2>/dev/null | sanitize_plist_xml > "$STAGE_DIR/installer/install_data_files/$safe_rel"; then
                            ((INSTALLER_LOG_COUNT++))
                        else
                            /bin/rm -f "$STAGE_DIR/installer/install_data_files/$safe_rel"
                        fi
                    else
                        /usr/bin/tail -n 10000 "$f" 2>/dev/null | sanitize_text > "$STAGE_DIR/installer/install_data_files/$safe_rel" || true
                        ((INSTALLER_LOG_COUNT++))
                    fi
                done
            done
        fi
    } | sanitize_text > "$STAGE_DIR/installer/install_data_inventory.txt"

    # 4. Inspect attached USB / mounted macOS Installer volumes (metadata only; never copy DMGs/PKGs)
    {
        print -r -- "=== Attached macOS Installer Volumes ==="
        local ivol app_cand iapp_ver iapp_build ss_dmg esd_dmg bs_dmg whole_efi
        local -a found_installers=()
        for ivol in /Volumes/*(/N); do
            [[ "${ivol:A}" == "/" || "$ivol" == "/Volumes/macOS Base System" ]] && continue
            local -a iapps=("$ivol"/Install\ macOS*.app(/N))
            if (( ${#iapps} == 0 )) && [[ ! -f "$ivol/.IAPhysicalMedia" ]]; then
                continue
            fi
            found_installers+=("$ivol")
            ((INSTALLER_USB_COUNT++))
            query_disk_metadata "$ivol" || true
            print -r -- ""
            print -r -- "--- Installer Volume: ${ivol:t} ---"
            print -r -- "Mount Point: $ivol"
            print -r -- "Device Identifier: ${EFI_META_DEV:-unknown}"
            print -r -- "Device Location: ${EFI_META_LOC:-unknown}"
            print -r -- "Protocol: ${EFI_META_PROTO:-unknown}"
            print -r -- "Media Name: ${EFI_META_MEDIA:-unknown}"
            if [[ -n "$EFI_META_WHOLE" ]]; then
                whole_efi="$(/usr/sbin/diskutil list "$EFI_META_WHOLE" 2>/dev/null | LC_ALL=C /usr/bin/awk '/^[[:space:]]*[0-9]+:[[:space:]]+EFI[[:space:]]/ {print $NF; exit}')"
                print -r -- "Companion EFI Partition: ${whole_efi:-none}"
            fi
            if [[ -f "$ivol/.IAPhysicalMedia" ]]; then
                print -r -- ".IAPhysicalMedia: present"
            fi
            for app_cand in "${iapps[@]}"; do
                iapp_ver="$(plist_read_key "$app_cand/Contents/Info.plist" "CFBundleShortVersionString" || echo "unknown")"
                iapp_build="$(plist_read_key "$app_cand/Contents/Info.plist" "CFBundleVersion" || echo "unknown")"
                print -r -- "Installer App: ${app_cand:t} (version ${iapp_ver}, build ${iapp_build})"
                ss_dmg="$app_cand/Contents/SharedSupport/SharedSupport.dmg"
                esd_dmg="$app_cand/Contents/SharedSupport/InstallESD.dmg"
                bs_dmg="$app_cand/Contents/SharedSupport/BaseSystem.dmg"
                [[ -f "$ss_dmg" ]] && print -r -- "  SharedSupport.dmg: $(/usr/bin/stat -f%z "$ss_dmg" 2>/dev/null || echo 0) bytes"
                [[ -f "$esd_dmg" ]] && print -r -- "  InstallESD.dmg: $(/usr/bin/stat -f%z "$esd_dmg" 2>/dev/null || echo 0) bytes"
                [[ -f "$bs_dmg" ]] && print -r -- "  BaseSystem.dmg: $(/usr/bin/stat -f%z "$bs_dmg" 2>/dev/null || echo 0) bytes"
            done
        done
        if (( ${#found_installers} == 0 )); then
            print -r -- "No mounted macOS Installer volumes found."
        fi
    } | sanitize_text > "$STAGE_DIR/installer/usb_installers.txt"

    record_section "installer_stage" "ok" "install_data_found=$INSTALLER_STAGE_DATA_FOUND usb_installers=$INSTALLER_USB_COUNT files=$INSTALLER_LOG_COUNT"
}

collect_offline_target() {
    [[ -n "$TARGET_VOL" ]] || return 0

    if [[ ! -d "$TARGET_VOL" ]]; then
        log_warn "Offline target path does not exist: $TARGET_VOL"
        record_section "offline_target" "failed" "path not found"
        return 0
    fi

    log_msg "Collecting diagnostics from offline target volume: $TARGET_VOL"
    /bin/mkdir -p "$STAGE_DIR/offline_target/patcher_logs" "$STAGE_DIR/offline_target/diagnostic_reports" "$STAGE_DIR/offline_target/var_log"

    resolve_apfs_volume_pair "$TARGET_VOL"
    local sys_root="$RESOLVED_SYS_ROOT"
    local data_root="$RESOLVED_DATA_ROOT"

    local off_manifest
    off_manifest="$(root_patch_manifest_of "$sys_root" || echo "")"
    off_manifest="${off_manifest%%$'\t'*}"

    {
        print -r -- "Target System Root: $sys_root"
        print -r -- "Target Data Root:   $data_root"
        [[ -n "$RESOLVED_CONTAINER" ]] && print -r -- "APFS Container:     $RESOLVED_CONTAINER"
        [[ -n "$RESOLVED_VOL_GROUP" ]] && print -r -- "APFS Volume Group:  $RESOLVED_VOL_GROUP"
        [[ -n "$RESOLVED_DEVICE_LOC" ]] && print -r -- "Device Location:    $RESOLVED_DEVICE_LOC"
        [[ -n "$RESOLVED_BUS_PROTOCOL" ]] && print -r -- "Bus Protocol:       $RESOLVED_BUS_PROTOCOL"
        [[ -n "$RESOLVED_MEDIA_NAME" ]] && print -r -- "Media Name:         $RESOLVED_MEDIA_NAME"
        print -r -- ""
        print -r -- "=== Target SystemVersion.plist ==="
        if [[ -f "$sys_root/System/Library/CoreServices/SystemVersion.plist" ]]; then
            /usr/bin/plutil -p "$sys_root/System/Library/CoreServices/SystemVersion.plist" 2>&1 || true
        else
            print -r -- "Not found"
        fi
        print -r -- ""
        print -r -- "=== Target root patch manifest ==="
        if [[ -n "$off_manifest" ]]; then
            print -r -- "$off_manifest"
            /usr/bin/plutil -p "$off_manifest" 2>&1 || true
        else
            print -r -- "Not found"
        fi
        print -r -- ""
        print -r -- "=== Target /Library/Extensions ==="
        /bin/ls -la "$data_root/Library/Extensions" 2>&1 || true
        print -r -- ""
        print -r -- "=== Target /Library/Developer/KDKs ==="
        /bin/ls -la "$data_root/Library/Developer/KDKs" 2>&1 || true
    } | sanitize_text > "$STAGE_DIR/offline_target/target_info.txt"

    if [[ -n "$off_manifest" ]]; then
        /usr/bin/plutil -convert xml1 -o "$STAGE_DIR/offline_target/root_patch_manifest.plist" "$off_manifest" 2>/dev/null || true
    fi

    copy_settings_plist "${data_root}${SETTINGS_PLIST}" "$STAGE_DIR/offline_target/global_settings.plist" ||
        copy_settings_plist "${data_root}${LEGACY_SETTINGS_PLIST}" "$STAGE_DIR/offline_target/global_settings_legacy.plist" || true

    local off_logs=0 off_diags=0 off_vars=0 f home
    typeset -a target_patcher_logs=()
    for home in "$data_root"/Users/*(N/); do
        target_patcher_logs+=(${(f)"$(patcher_logs_in_home "$home")"})
    done
    target_patcher_logs+=("$data_root"/Users/Shared/BridgePatcher_*.log(N.om[1,5]))
    for f in "${target_patcher_logs[@]}"; do
        [[ -f "$f" && -r "$f" ]] || continue
        sanitize_text < "$f" > "$STAGE_DIR/offline_target/patcher_logs/${f:t}"
        ((off_logs++))
    done

    if [[ -d "$WORK_DIR/privileged/offline_diag" ]]; then
        for f in "$WORK_DIR/privileged/offline_diag"/*(N.); do
            sanitize_text < "$f" > "$STAGE_DIR/offline_target/diagnostic_reports/$(sanitize_filename "${f:t}")"
            ((off_diags++))
        done
    fi
    if [[ $off_diags -eq 0 ]]; then
        typeset -a target_diags=(
            "$data_root"/Library/Logs/DiagnosticReports/*.panic(N.om[1,25])
            "$data_root"/Library/Logs/DiagnosticReports/*.gpuRestart(N.om[1,15])
            "$data_root"/Library/Logs/DiagnosticReports/*Bridge*(N.om[1,20])
            "$data_root"/Library/Logs/DiagnosticReports/*SEP*(N.om[1,20])
            "$data_root"/Library/Logs/DiagnosticReports/*.ips(N.om[1,30])
            "$data_root"/Library/Logs/DiagnosticReports/*.crash(N.om[1,20])
        )
        for f in "${target_diags[@]}"; do
            [[ -f "$f" && -r "$f" ]] || continue
            sanitize_text < "$f" > "$STAGE_DIR/offline_target/diagnostic_reports/$(sanitize_filename "${f:t}")"
            ((off_diags++))
        done
    fi

    if [[ -d "$WORK_DIR/privileged/offline_var_log" ]]; then
        for f in "$WORK_DIR/privileged/offline_var_log"/*(N.); do
            sanitize_text < "$f" > "$STAGE_DIR/offline_target/var_log/${f:t}"
            ((off_vars++))
        done
    fi
    if [[ $off_vars -eq 0 ]]; then
        for f in "$data_root"/private/var/log/install.log "$data_root"/private/var/log/system.log "$data_root"/private/var/log/wifi.log "$data_root"/private/var/log/fsck_apfs.log; do
            [[ -f "$f" && -r "$f" ]] || continue
            /usr/bin/tail -n 25000 "$f" 2>/dev/null | sanitize_text > "$STAGE_DIR/offline_target/var_log/${f:t}"
            ((off_vars++))
        done
    fi

    OFFLINE_DIAG_FILES=0
    OFFLINE_DIAG_BYTES=0
    OFFLINE_DIAG_STATUS="none"
    if [[ $INCLUDE_UNIFIED_LOG -eq 0 ]]; then
        OFFLINE_DIAG_STATUS="skipped (--no-unified-log)"
    elif [[ $REDACT_IDENTIFIERS -eq 1 ]]; then
        OFFLINE_DIAG_STATUS="skipped (--redact-identifiers; binary tracev3 cannot be text-redacted)"
    else
        local off_diag_dst="$STAGE_DIR/offline_target/diagnostics"
        if [[ -d "$WORK_DIR/privileged/offline_diagnostics" ]]; then
            /bin/rm -rf "$off_diag_dst"
            /bin/mv "$WORK_DIR/privileged/offline_diagnostics" "$off_diag_dst" 2>/dev/null || true
        elif [[ -d "$data_root/private/var/db/diagnostics" ]]; then
            copy_offline_diagnostics_store "$data_root/private/var/db/diagnostics" "$off_diag_dst" || true
        fi
        if [[ -d "$off_diag_dst" ]]; then
            local df dsz
            for df in "$off_diag_dst"/**/*.tracev3(N.); do
                ((OFFLINE_DIAG_FILES++))
            done
            for df in "$off_diag_dst"/**/*(N.); do
                dsz="$(/usr/bin/stat -f%z "$df" 2>/dev/null || echo 0)"
                [[ "$dsz" == <-> ]] && OFFLINE_DIAG_BYTES=$(( OFFLINE_DIAG_BYTES + dsz ))
            done
            if (( OFFLINE_DIAG_FILES > 0 )); then
                OFFLINE_DIAG_STATUS="captured (${OFFLINE_DIAG_FILES} tracev3, ${OFFLINE_DIAG_BYTES}B)"
            else
                /bin/rm -rf "$off_diag_dst"
                OFFLINE_DIAG_STATUS="not found"
            fi
        elif [[ -d "$data_root/private/var/db/diagnostics" && ! -r "$data_root/private/var/db/diagnostics" ]]; then
            OFFLINE_DIAG_STATUS="unavailable (needs admin access)"
        else
            OFFLINE_DIAG_STATUS="not found"
        fi
    fi

    {
        print -r -- ""
        print -r -- "=== Target private/var/db/diagnostics ==="
        print -r -- "Status: $OFFLINE_DIAG_STATUS"
    } | sanitize_text >> "$STAGE_DIR/offline_target/target_info.txt"

    collect_offline_drive_report "$sys_root" "$data_root"

    OFFLINE_CAPTURED=1
    record_section "offline_target" "ok" "patcher_logs=$off_logs diag=$off_diags var_log=$off_vars diagnostics=$OFFLINE_DIAG_STATUS"
}

# Report on the drive of the panic install: which disk it is on and how it is connected, its
# APFS container and volume group, encryption / FileVault state and crypto users, and the
# read-only file system check the privileged helper ran on it (if admin access was given).
collect_offline_drive_report() {
    local sys_root="$1"
    local data_root="$2"
    local v info container
    typeset -U vols=("$sys_root" "$data_root")

    local sv="$sys_root/System/Library/CoreServices/SystemVersion.plist"
    if [[ -f "$sv" ]]; then
        OFFLINE_MACOS="macOS $(plist_read_key "$sv" "ProductVersion" || echo "unknown") ($(plist_read_key "$sv" "ProductBuildVersion" || echo "unknown build"))"
    else
        OFFLINE_MACOS="no macOS found"
    fi

    {
        print -r -- "Panic install: $sys_root"
        print -r -- "System: $OFFLINE_MACOS"
        for v in "${vols[@]}"; do
            print -r -- ""
            print -r -- "=== diskutil info $v ==="
            /usr/sbin/diskutil info "$v" 2>&1 || true
            print -r -- ""
            print -r -- "=== diskutil apfs listCryptoUsers $v ==="
            /usr/sbin/diskutil apfs listCryptoUsers "$v" 2>&1 || true
        done
        container="$(/usr/sbin/diskutil info "$sys_root" 2>/dev/null | LC_ALL=C /usr/bin/awk -F': *' '/APFS Container:/ {print $2; exit}')"
        if [[ -n "$container" ]]; then
            print -r -- ""
            print -r -- "=== diskutil apfs list $container ==="
            /usr/sbin/diskutil apfs list "$container" 2>&1 || true
        fi
    } | sanitize_text > "$STAGE_DIR/offline_target/drive_info.txt"

    # Summary values: the system volume tells the disk, the data volume the encryption state
    info="$(/usr/sbin/diskutil info "$sys_root" 2>/dev/null)"
    OFFLINE_DRIVE="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '
        /Device Identifier:/ {dev=$2} /Protocol:/ {proto=$2} /Device Location:/ {loc=$2}
        END {s=dev; if (proto != "") s=s ", " proto; if (loc != "") s=s ", " loc; print s}')"
    info="$(/usr/sbin/diskutil info "$data_root" 2>/dev/null)"
    OFFLINE_ENCRYPTION="$(print -r -- "$info" | LC_ALL=C /usr/bin/awk -F': *' '
        /^ *(FileVault|Encrypted|Locked):/ {k=$1; sub(/^ */, "", k); s=s (s == "" ? "" : ", ") k " " $2}
        END {print s}')"

    if [[ -s "$WORK_DIR/privileged/offline_verify.txt" ]]; then
        sanitize_text < "$WORK_DIR/privileged/offline_verify.txt" > "$STAGE_DIR/offline_target/verify_volume.txt"
        OFFLINE_VERIFY="$(LC_ALL=C /usr/bin/awk '/^=== / {vol=$0; sub(/^=== diskutil verifyVolume /, "", vol); sub(/ ===$/, "", vol)}
            /^exit code: / {res = res (res == "" ? "" : "; ") vol ": " ($3 == "0" ? "OK" : "FAILED (" last ")")}
            NF && !/^exit code: / && !/^=== / {last=$0} END {print res}' "$WORK_DIR/privileged/offline_verify.txt")"
    else
        OFFLINE_VERIFY="not run (needs admin access)"
    fi
}

# Panic summary for T2 research: for every staged panic report, the panic line, whether it
# names the SEP / AppleKeyStore / bridgeOS, and the kexts in its backtrace. Works on both
# plain .panic files and .ips files, where the panic text is one JSON string with "\n" escapes.
summarize_panic_report() {
    LC_ALL=C /usr/bin/awk '
    {
        gsub(/\\n/, "\n")
        gsub(/\\"/, "\"")
        n = split($0, parts, "\n")
        for (i = 1; i <= n; i++) {
            l = parts[i]
            if (panic_line == "" && index(l, "panic(cpu") > 0) {
                panic_line = substr(l, index(l, "panic(cpu"), 300)
            }
            low = tolower(l)
            if (index(low, "applekeystore") > 0) kw["AppleKeyStore"] = 1
            if (index(low, "applesep") > 0 || l ~ /(^|[^A-Za-z])SEP([^A-Za-z]|$)/) kw["SEP"] = 1
            if (index(low, "bridgeos") > 0 || index(low, "ibridge") > 0) kw["bridgeOS"] = 1
            if (index(l, "Kernel Extensions in backtrace") > 0) { in_bt = 1; continue }
            if (in_bt) {
                if (l ~ /^[[:space:]]*(com|org|net|as|io)\.[A-Za-z0-9._-]+/) {
                    k = l; sub(/^[[:space:]]*/, "", k); sub(/[^A-Za-z0-9._-].*/, "", k)
                    if (!(k in seen)) { seen[k] = 1; kexts = kexts (kexts == "" ? "" : ", ") k }
                } else if (l !~ /dependency:/) {
                    in_bt = 0
                }
            }
        }
    }
    END {
        if (panic_line == "") exit 1
        keys = ""
        for (k in kw) keys = keys (keys == "" ? "" : ", ") k
        print "panic: " panic_line
        print "names: " (keys == "" ? "-" : keys)
        print "kexts in backtrace: " (kexts == "" ? "-" : kexts)
    }' "$1"
}

# Find My Mac and Activation Lock status, without the Find My tokens themselves (the status text
# must not name the token variable, or sanitize_text would cut it off): Find My Mac
# keeps its token in the fmm-mobileme-token-FMM NVRAM variable, and system_profiler reports
# "Activation Lock Status" on Macs that support it (T2 and newer).
detect_find_my_and_activation_lock() {
    local nvram_out al
    if nvram_out="$(/usr/sbin/nvram -p 2>/dev/null)" && [[ -n "$nvram_out" ]]; then
        if print -r -- "$nvram_out" | LC_ALL=C /usr/bin/awk -F'\t' '$1 == "fmm-mobileme-token-FMM" {found=1} END {exit !found}'; then
            FIND_MY_STATUS="enabled (Find My Mac token is set in NVRAM)"
        else
            FIND_MY_STATUS="disabled (no Find My Mac token in NVRAM)"
        fi
    fi
    al="$(LC_ALL=C /usr/bin/awk -F': *' '/Activation Lock Status:/ {print $2; exit}' "$STAGE_DIR/hardware/system_profiler.txt" 2>/dev/null)"
    if [[ -n "$al" ]]; then
        ACTIVATION_LOCK_STATUS="$al"
    else
        ACTIVATION_LOCK_STATUS="not reported by system_profiler"
    fi
}

collect_t2_research() {
    log_msg "Collecting T2 / SEP / bridgeOS research summary..."
    /bin/mkdir -p "$STAGE_DIR/t2"

    /usr/sbin/system_profiler -timeout 20 SPiBridgeDataType 2>&1 | sanitize_text > "$STAGE_DIR/t2/ibridge.txt" || true
    local fw
    fw="$(LC_ALL=C /usr/bin/awk -F': *' '/Firmware Version:/ {print $2; exit}' "$STAGE_DIR/t2/ibridge.txt" 2>/dev/null)"
    [[ -n "$fw" ]] && T2_BRIDGE_FIRMWARE="$fw"
    detect_find_my_and_activation_lock

    # Counters are updated here, so the loop must not run in a pipeline subshell
    local f summary newest_mtime=0 mtime
    local raw_out="$WORK_DIR/panic_signatures.raw"
    {
        print -r -- "T2 bridge firmware: $T2_BRIDGE_FIRMWARE"
        print -r -- ""
        for f in "$STAGE_DIR"/logs/diagnostic_reports/*(N.) "$STAGE_DIR"/offline_target/diagnostic_reports/*(N.); do
            summary="$(summarize_panic_report "$f")" || continue
            ((T2_PANIC_TOTAL++))
            if print -r -- "$summary" | /usr/bin/grep -qE '^names: .*(SEP|AppleKeyStore)'; then
                ((T2_PANIC_SEP++))
            fi
            mtime="$(/usr/bin/stat -f%m "$f" 2>/dev/null || echo 0)"
            if [[ "$mtime" == <-> && $mtime -ge $newest_mtime ]]; then
                newest_mtime=$mtime
                T2_LATEST_PANIC="$(print -r -- "$summary" | /usr/bin/sed -n 's/^panic: //p')"
            fi
            print -r -- "== ${f#$STAGE_DIR/}"
            print -r -- "$summary"
            print -r -- ""
        done
        print -r -- "Panic reports: $T2_PANIC_TOTAL (naming SEP or AppleKeyStore: $T2_PANIC_SEP)"
    } > "$raw_out"
    sanitize_text < "$raw_out" > "$STAGE_DIR/t2/panic_signatures.txt"
    /bin/rm -f "$raw_out"

    {
        print -r -- "Find My Mac:       $FIND_MY_STATUS"
        print -r -- "Activation Lock:   $ACTIVATION_LOCK_STATUS"
    } > "$STAGE_DIR/t2/find_my_activation_lock.txt"

    record_section "t2" "ok" "bridge_fw=$T2_BRIDGE_FIRMWARE panics=$T2_PANIC_TOTAL sep_or_keystore=$T2_PANIC_SEP"
}

collect_optional_sysdiagnose() {
    [[ $INCLUDE_SYSDIAGNOSE -eq 1 ]] || return 0
    if [[ ! -x "/usr/bin/sysdiagnose" ]]; then
        log_warn "sysdiagnose binary unavailable."
        record_section "sysdiagnose" "skipped" "binary unavailable"
        return 0
    fi
    log_msg "Running Apple sysdiagnose (--sysdiagnose requested; output is large and unredacted)..."
    /bin/mkdir -p "$STAGE_DIR/sysdiagnose"
    if /usr/bin/sysdiagnose -b -u -f "$STAGE_DIR/sysdiagnose" >/dev/null 2>&1; then
        record_section "sysdiagnose" "ok" "captured (unredacted binary archive)"
    else
        log_warn "sysdiagnose failed or requires root."
        record_section "sysdiagnose" "failed" "sysdiagnose returned non-zero"
    fi
}

generate_summary_and_manifest() {
    local real_model reported_model build_model os_ver os_build xnu_rel patcher_nvram oc_nvram
    reported_model="$(/usr/sbin/sysctl -n hw.model 2>/dev/null || echo "Unknown")"
    real_model="$(nvram_get_clean "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:oem-product" || echo "")"
    [[ -z "$real_model" ]] && real_model="$reported_model"
    build_model="$(patcher_nvram_get Model || echo "Not set")"
    os_ver="$(/usr/bin/sw_vers -productVersion 2>/dev/null || echo "Unknown")"
    os_build="$(/usr/bin/sw_vers -buildVersion 2>/dev/null || echo "Unknown")"
    xnu_rel="$(/usr/bin/uname -r 2>/dev/null || echo "Unknown")"
    patcher_nvram="$(patcher_nvram_get Version || echo "Not set")"
    oc_nvram="$(nvram_get_clean "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:opencore-version" || echo "Not set")"

    local root_patch_ver="Not patched / unknown"
    local manifest_info
    if manifest_info="$(root_patch_manifest_of "")"; then
        local rpv rpd
        rpv="$(plist_read_key "${manifest_info%%$'\t'*}" "${manifest_info#*$'\t'}" || echo "unknown")"
        rpd="$(plist_read_key "${manifest_info%%$'\t'*}" "Time Patched" || echo "")"
        root_patch_ver="${rpv}${rpd:+ ($rpd)}"
    fi

    local sip_line auth_root_line
    sip_line="$(/usr/bin/csrutil status 2>&1 | /usr/bin/head -n 1 || echo "Unknown")"
    auth_root_line="$(/usr/bin/csrutil authenticated-root status 2>&1 | /usr/bin/head -n 1 || echo "Unknown")"

    local safe_stage safe_note safe_target
    safe_stage="$(sanitize_string "$ISSUE_STAGE")"
    safe_note="$(sanitize_string "$ISSUE_NOTE")"
    safe_target="$(sanitize_string "$TARGET_VOL")"

    typeset -ga QUICK_HEALTH_NOTES=()
    local t2_guid="94B73556-2197-4702-82A8-3E1337DAFBFB"
    local is_t2_host=0 is_dropped_t2_host=0 expected_wifi_chip=""
    case "$real_model" in
        MacBookAir8,1|MacBookAir8,2)
            is_t2_host=1; is_dropped_t2_host=1; expected_wifi_chip="C-4355__s-C1" ;;
        MacBookAir9,1|MacBookPro15,4|MacBookPro16,3)
            is_t2_host=1; is_dropped_t2_host=1; expected_wifi_chip="C-4377__s-B3" ;;
        iMacPro1,1|MacBookPro15,1|MacBookPro15,2|MacBookPro15,3|Macmini8,1)
            is_t2_host=1; is_dropped_t2_host=1 ;;
        MacBookPro16,1|MacBookPro16,2|MacBookPro16,4|iMac20,1|iMac20,2|MacPro7,1)
            is_t2_host=1 ;;
    esac
    local active_boot_args boot_args_len=0
    active_boot_args="$(nvram_get_clean "7C436110-AB2A-4BBB-A880-FE41995C9F82:boot-args" || echo "")"
    boot_args_len=${#active_boot_args}
    local xnu_major="${xnu_rel%%.*}"

    if [[ $is_t2_host -eq 1 ]]; then
        local hc_pol
        hc_pol="$(nvram_get_raw_value "${t2_guid}:AppleSecureBootPolicy" || echo "")"
        if [[ -n "$hc_pol" && "$hc_pol" != "%00" && "$hc_pol" != "%00%00%00%00" && "$hc_pol" != "0" ]]; then
            QUICK_HEALTH_NOTES+=("T2 Secure Boot Policy is not No Security ($hc_pol); set No Security in native Recovery Startup Security Utility.")
        fi
        local hc_coproc
        hc_coproc="$(/usr/sbin/ioreg -l -w0 -p IODeviceTree -r -n platform -d 1 2>/dev/null | LC_ALL=C /usr/bin/awk -F'= ' '/"apple-coprocessor-version"/ {print $2; exit}' | /usr/bin/tr -d ' \t\r' || true)"
        if [[ -z "$hc_coproc" || "$hc_coproc" == "<00000000>" ]]; then
            QUICK_HEALTH_NOTES+=("apple-coprocessor-version missing or zero in IODeviceTree:/efi/platform (check OpenCore DataHub overrides).")
        fi
    fi

    if [[ $IS_RECOVERY -eq 0 && " $active_boot_args " == *" -igfxvesa "* || $IS_RECOVERY -eq 0 && " $active_boot_args " == *" -wegoff "* ]]; then
        QUICK_HEALTH_NOTES+=("Installer workaround graphics flag (-igfxvesa / -wegoff) is still active in desktop boot-args; uncheck T2 Installer Workaround and rebuild OpenCore.")
    fi
    if (( boot_args_len > 255 )); then
        QUICK_HEALTH_NOTES+=("Active boot-args length is ${boot_args_len} chars (>255); trailing flags will be truncated in panic-screen photos.")
    fi
    if [[ $is_dropped_t2_host -eq 1 ]]; then
        typeset -a hc_dl_files=(/System/Volumes/Preboot/*/downlevel/current/*(N))
        if (( ${#hc_dl_files} > 0 )); then
            QUICK_HEALTH_NOTES+=("Staged Preboot down-level Cryptex detected; ensure T2TahoeFixup >= 1.1.9 is installed before rebooting Tahoe.")
        fi
    fi
    if [[ -n "$expected_wifi_chip" && "$xnu_major" == <-> && $xnu_major -ge 25 ]]; then
        if [[ ! -d "/usr/local/share/firmware/wifi/${expected_wifi_chip}" ]]; then
            QUICK_HEALTH_NOTES+=("Dropped T2 Wi-Fi model ($real_model) on Tahoe is missing /usr/local/share/firmware/wifi/${expected_wifi_chip}.")
        fi
    fi

    local ts_utc
    ts_utc="$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)"

    {
        print -r -- "# PatchCraft Diagnostic Bundle Summary"
        print -r -- ""
        print -r -- "- Captured (UTC): $ts_utc"
        print -r -- "- Collector Version: $SCRIPT_VERSION"
        print -r -- "- Environment: $([[ $IS_RECOVERY -eq 1 ]] && echo "RecoveryOS/Installer" || echo "macOS") (elevated: $ELEVATION_METHOD)"
        [[ -n "$safe_stage" ]] && print -r -- "- Reported Stage: $safe_stage"
        [[ -n "$safe_note" ]] && print -r -- "- User Note: $safe_note"
        print -r -- ""
        print -r -- "## Running System (the macOS the collector ran on)"
        print -r -- ""
        print -r -- "- Real Mac Model: \`$real_model\` (Reported SMBIOS: \`$reported_model\`, Build Model: \`$build_model\`)"
        print -r -- "- macOS: \`$os_ver ($os_build)\` / XNU \`$xnu_rel\`"
        print -r -- "- Booted OpenCore: \`$oc_nvram\` | Booted Patcher: \`$patcher_nvram\`"
        print -r -- "- Root Patch Status: \`$root_patch_ver\`"
        print -r -- "- SIP: $sip_line"
        print -r -- "- Authenticated Root: $auth_root_line"
        print -r -- ""
        print -r -- "## Panic Install (the macOS picked as the one that had the kernel panic)"
        print -r -- ""
        if [[ $OFFLINE_CAPTURED -eq 1 ]]; then
            print -r -- "- Volume: \`$safe_target\` ($OFFLINE_MACOS)"
            print -r -- "- Drive: ${OFFLINE_DRIVE:-unknown}"
            print -r -- "- Encryption: ${OFFLINE_ENCRYPTION:-unknown}"
            print -r -- "- File system check: $OFFLINE_VERIFY"
            if (( OFFLINE_DIAG_FILES > 0 )); then
                print -r -- "- Offline unified log store: $OFFLINE_DIAG_FILES .tracev3 file(s) (~$(( (OFFLINE_DIAG_BYTES + 1048575) / 1048576 )) MB, unredacted binary) in \`offline_target/diagnostics/\`"
            elif [[ -n "$OFFLINE_DIAG_STATUS" && "$OFFLINE_DIAG_STATUS" != "none" ]]; then
                print -r -- "- Offline unified log store: $OFFLINE_DIAG_STATUS"
            fi
            print -r -- "- Details: \`offline_target/drive_info.txt\`, \`offline_target/verify_volume.txt\`"
        else
            print -r -- "- The macOS running now (or not specified)"
        fi
        print -r -- ""
        print -r -- "## T2 / SEP Snapshot"
        print -r -- ""
        print -r -- "- T2 bridge firmware: \`$T2_BRIDGE_FIRMWARE\`"
        print -r -- "- Find My Mac: $FIND_MY_STATUS"
        print -r -- "- Activation Lock: $ACTIVATION_LOCK_STATUS"
        print -r -- "- Panic reports: $T2_PANIC_TOTAL (naming SEP or AppleKeyStore: $T2_PANIC_SEP)"
        [[ -n "$T2_LATEST_PANIC" ]] && print -r -- "- Newest panic: \`$T2_LATEST_PANIC\`"
        print -r -- ""
        print -r -- "## Collected Contents"
        print -r -- ""
        print -r -- "- Hardware specs & sanitized IORegistry XML: \`hardware/\`"
        print -r -- "- OS, security, NVRAM, disks, kexts, dmesg: \`system/\`"
        print -r -- "- Patcher state, root patch manifest, settings, logs ($APP_LOG_COUNT): \`patcher/\`"
        print -r -- "- Sanitized EFI configs ($EFI_COUNT) & OpenCore/Lilu logs ($OC_LOG_COUNT): \`efi/\`"
        print -r -- "- Kernel panics & crash reports ($PANIC_COUNT), /var/log ($VAR_LOG_COUNT): \`logs/\`"
        print -r -- "- Unified logs (filtered + full plain text): \`logs/unified_filtered/\`, \`logs/unified_full/\`"
        print -r -- "- T2 bridge info & panic signatures: \`t2/\`, ARV & boot signals: \`system/t2_arv_status.txt\`, \`system/t2_boot_signals.txt\`, T2/SEP unified log slice: \`logs/unified_filtered/t2_sep_bridge.log\`"
        print -r -- "- Stage 1 / Stage 2 installer & Update Assistant diagnostics (install data found: $INSTALLER_STAGE_DATA_FOUND, USB installers: $INSTALLER_USB_COUNT, files: $INSTALLER_LOG_COUNT): \`installer/\`, \`logs/unified_filtered/installer_and_msu.log\`"
        print -r -- "- Screenshots ($SCREENSHOT_COUNT captured, $ATTACHED_COUNT attached): \`screenshots/\`"
        print -r -- ""
        print -r -- "## Automatic Privacy Redaction"
        print -r -- ""
        print -r -- "Before packaging, the collector automatically scrubbed:"
        print -r -- "- MAC addresses, FindMy/iCloud/Bluetooth NVRAM tokens, computer and user names"
        print -r -- "- Wi-Fi SSIDs/BSSIDs/passphrases, email addresses, and local \`/Users/<username>\` paths (preserving \`/Users/Shared\`)"
        print -r -- ""
        if [[ $REDACT_IDENTIFIERS -eq 1 ]]; then
            print -r -- "Hardware identifiers (serial numbers, MLB, ROM, UUIDs, spoofed serial NVRAM keys, and OpenCore ApECID) were also redacted (--redact-identifiers)."
        else
            print -r -- "Kept on purpose for T2 research: serial numbers (Mac, MLB, USB devices, disks), ROM, UUIDs, spoofed serial NVRAM variables and OpenCore ApECID. Share this bundle privately."
        fi
        print -r -- ""
        if [[ ${#QUICK_HEALTH_NOTES[@]} -gt 0 ]]; then
            print -r -- "## Quick Health Checks"
            print -r -- ""
            local hcn
            for hcn in "${QUICK_HEALTH_NOTES[@]}"; do
                print -r -- "- $(sanitize_string "$hcn")"
            done
            print -r -- ""
        fi
        if [[ ${#WARNINGS[@]} -gt 0 ]]; then
            print -r -- "## Warnings"
            print -r -- ""
            local w
            for w in "${WARNINGS[@]}"; do
                print -r -- "- $(sanitize_string "$w")"
            done
            print -r -- ""
        fi
        print -r -- "## Paste-Ready GitHub Issue Snippet"
        print -r -- ""
        print -r -- "\`\`\`"
        print -r -- "Model: $real_model (SMBIOS: $reported_model, Build: $build_model)"
        print -r -- "macOS: $os_ver ($os_build) | XNU $xnu_rel"
        print -r -- "Booted OC / Patcher: $oc_nvram / $patcher_nvram"
        print -r -- "Root Patches: $root_patch_ver"
        print -r -- "SIP: $sip_line | AuthRoot: $auth_root_line"
        print -r -- "Find My Mac: $FIND_MY_STATUS | Activation Lock: $ACTIVATION_LOCK_STATUS"
        [[ $OFFLINE_CAPTURED -eq 1 ]] && print -r -- "Panic install: ${safe_target:t} ($OFFLINE_MACOS) on ${OFFLINE_DRIVE:-unknown drive} | check: $OFFLINE_VERIFY"
        [[ -n "$safe_stage" ]] && print -r -- "Stage: $safe_stage"
        [[ -n "$safe_note" ]] && print -r -- "Note: $safe_note"
        print -r -- "\`\`\`"
    } | sanitize_text > "$STAGE_DIR/SUMMARY.md"

    {
        print -r -- "{"
        print -r -- "  \"schema_version\": 1,"
        print -r -- "  \"collector_version\": \"$(json_escape "$SCRIPT_VERSION")\","
        print -r -- "  \"captured_utc\": \"$(json_escape "$ts_utc")\","
        print -r -- "  \"bundle_name\": \"$(json_escape "$BUNDLE_NAME")\","
        print -r -- "  \"environment\": {"
        print -r -- "    \"is_recovery\": $([[ $IS_RECOVERY -eq 1 ]] && echo true || echo false),"
        print -r -- "    \"has_gui\": $([[ $HAS_GUI -eq 1 ]] && echo true || echo false),"
        print -r -- "    \"elevated\": $([[ $ELEVATED -eq 1 ]] && echo true || echo false),"
        print -r -- "    \"elevation_method\": \"$(json_escape "$ELEVATION_METHOD")\""
        print -r -- "  },"
        print -r -- "  \"host\": {"
        print -r -- "    \"real_model\": \"$(json_escape "$real_model")\","
        print -r -- "    \"reported_model\": \"$(json_escape "$reported_model")\","
        print -r -- "    \"build_model\": \"$(json_escape "$build_model")\","
        print -r -- "    \"macos_version\": \"$(json_escape "$os_ver")\","
        print -r -- "    \"macos_build\": \"$(json_escape "$os_build")\","
        print -r -- "    \"xnu_release\": \"$(json_escape "$xnu_rel")\","
        print -r -- "    \"patcher_nvram_version\": \"$(json_escape "$patcher_nvram")\","
        print -r -- "    \"opencore_nvram_version\": \"$(json_escape "$oc_nvram")\","
        print -r -- "    \"root_patch_status\": \"$(json_escape "$root_patch_ver")\""
        print -r -- "  },"
        print -r -- "  \"issue\": {"
        print -r -- "    \"stage\": \"$(json_escape "$safe_stage")\","
        print -r -- "    \"note\": \"$(json_escape "$safe_note")\""
        print -r -- "  },"
        print -r -- "  \"panic_install\": {"
        print -r -- "    \"volume\": \"$(json_escape "$safe_target")\","
        print -r -- "    \"macos\": \"$(json_escape "$OFFLINE_MACOS")\","
        print -r -- "    \"drive\": \"$(json_escape "$OFFLINE_DRIVE")\","
        print -r -- "    \"encryption\": \"$(json_escape "$OFFLINE_ENCRYPTION")\","
        print -r -- "    \"file_system_check\": \"$(json_escape "$(sanitize_string "$OFFLINE_VERIFY")")\","
        print -r -- "    \"offline_diagnostics_files\": $OFFLINE_DIAG_FILES,"
        print -r -- "    \"offline_diagnostics_bytes\": $OFFLINE_DIAG_BYTES,"
        print -r -- "    \"offline_diagnostics_status\": \"$(json_escape "$OFFLINE_DIAG_STATUS")\""
        print -r -- "  },"
        print -r -- "  \"t2\": {"
        print -r -- "    \"bridge_firmware\": \"$(json_escape "$T2_BRIDGE_FIRMWARE")\","
        print -r -- "    \"panic_reports\": $T2_PANIC_TOTAL,"
        print -r -- "    \"panic_reports_sep_or_keystore\": $T2_PANIC_SEP,"
        print -r -- "    \"find_my_mac\": \"$(json_escape "$FIND_MY_STATUS")\","
        print -r -- "    \"activation_lock\": \"$(json_escape "$ACTIVATION_LOCK_STATUS")\","
        print -r -- "    \"newest_panic\": \"$(json_escape "$(sanitize_string "$T2_LATEST_PANIC")")\""
        print -r -- "  },"
        print -r -- "  \"counts\": {"
        print -r -- "    \"efi_trees\": $EFI_COUNT,"
        print -r -- "    \"opencore_logs\": $OC_LOG_COUNT,"
        print -r -- "    \"patcher_logs\": $APP_LOG_COUNT,"
        print -r -- "    \"diagnostic_reports\": $PANIC_COUNT,"
        print -r -- "    \"var_logs\": $VAR_LOG_COUNT,"
        print -r -- "    \"installer_files\": $INSTALLER_LOG_COUNT,"
        print -r -- "    \"screenshots_captured\": $SCREENSHOT_COUNT,"
        print -r -- "    \"images_attached\": $ATTACHED_COUNT"
        print -r -- "  },"
        print -r -- "  \"installer\": {"
        print -r -- "    \"install_data_found\": $([[ $INSTALLER_STAGE_DATA_FOUND -eq 1 ]] && echo true || echo false),"
        print -r -- "    \"usb_installers_found\": $INSTALLER_USB_COUNT,"
        print -r -- "    \"files_captured\": $INSTALLER_LOG_COUNT"
        print -r -- "  },"
        print -r -- "  \"redaction\": {"
        print -r -- "    \"enabled\": true,"
        print -r -- "    \"identifiers_redacted\": $([[ $REDACT_IDENTIFIERS -eq 1 ]] && echo true || echo false),"
        print -r -- "    \"scope\": [\"text_logs\", \"config_plist\", \"ioreg_xml\"],"
        if [[ $REDACT_IDENTIFIERS -eq 1 ]]; then
            print -r -- "    \"scrubbed_categories\": [\"hardware_identifiers\", \"mac_addresses\", \"findmy_icloud_tokens\", \"wifi_ssid_bssid\", \"emails\", \"local_usernames\"]"
        else
            print -r -- "    \"scrubbed_categories\": [\"mac_addresses\", \"findmy_icloud_tokens\", \"wifi_ssid_bssid\", \"emails\", \"local_usernames\"]"
        fi
        print -r -- "  },"
        print -r -- "  \"sections\": ["
        local idx=0 total=${#SECTION_STATUSES[@]} entry s_name s_stat s_det comma
        for entry in "${SECTION_STATUSES[@]}"; do
            ((idx++))
            s_name="${entry%%|*}"
            s_stat="${${entry#*|}%%|*}"
            s_det="$(sanitize_string "${entry#*|"${s_stat}"|}")"
            comma=","
            [[ $idx -eq $total ]] && comma=""
            print -r -- "    {\"name\": \"$(json_escape "$s_name")\", \"status\": \"$(json_escape "$s_stat")\", \"detail\": \"$(json_escape "$s_det")\"}${comma}"
        done
        print -r -- "  ],"
        print -r -- "  \"warnings\": ["
        idx=0
        total=${#WARNINGS[@]}
        local w safe_w
        for w in "${WARNINGS[@]}"; do
            ((idx++))
            safe_w="$(sanitize_string "$w")"
            comma=","
            [[ $idx -eq $total ]] && comma=""
            print -r -- "    \"$(json_escape "$safe_w")\"${comma}"
        done
        print -r -- "  ]"
        print -r -- "}"
    } > "$STAGE_DIR/manifest.json"
}

package_split_offline_diagnostics() {
    local max_bytes="$1"
    local diag_zip="$OUT_DIR/${BUNDLE_NAME}-part4-offline-diagnostics.zip"
    /bin/rm -f "$diag_zip"
    (cd "$WORK_DIR" && /usr/bin/zip -rq "$diag_zip" "${BUNDLE_NAME}/SUMMARY.md" "${BUNDLE_NAME}/manifest.json" "${BUNDLE_NAME}/offline_target/diagnostics")
    local diag_zip_size
    diag_zip_size="$(/usr/bin/stat -f%z "$diag_zip" 2>/dev/null || echo 0)"
    if [[ $diag_zip_size -le $max_bytes ]]; then
        OUTPUT_ARCHIVES+=("$diag_zip")
        return 0
    fi

    /bin/rm -f "$diag_zip"
    local -a diag_rels=()
    [[ -f "$STAGE_DIR/offline_target/diagnostics/version.plist" ]] && diag_rels+=("${BUNDLE_NAME}/offline_target/diagnostics/version.plist")
    local sub f
    for sub in timesync Special HighVolume Persist; do
        for f in "$STAGE_DIR/offline_target/diagnostics/$sub"/*(N.); do
            diag_rels+=("${BUNDLE_NAME}/offline_target/diagnostics/${sub}/${f:t}")
        done
    done

    local raw_budget=$(( max_bytes * 92 / 100 ))
    [[ $raw_budget -lt 65536 ]] && raw_budget=65536
    local part_idx=0 batch_bytes=0 fsize rel part_zip
    local -a batch=()
    for rel in "${diag_rels[@]}"; do
        fsize="$(/usr/bin/stat -f%z "$WORK_DIR/$rel" 2>/dev/null || echo 0)"
        [[ "$fsize" == <-> ]] || fsize=0
        if (( ${#batch[@]} > 0 && batch_bytes + fsize > raw_budget )); then
            ((part_idx++))
            part_zip="$OUT_DIR/${BUNDLE_NAME}-part4-${part_idx}-offline-diagnostics.zip"
            /bin/rm -f "$part_zip"
            (cd "$WORK_DIR" && /usr/bin/zip -rq "$part_zip" "${BUNDLE_NAME}/SUMMARY.md" "${BUNDLE_NAME}/manifest.json" "${batch[@]}")
            OUTPUT_ARCHIVES+=("$part_zip")
            batch=()
            batch_bytes=0
        fi
        batch+=("$rel")
        batch_bytes=$(( batch_bytes + fsize ))
    done
    if (( ${#batch[@]} > 0 )); then
        ((part_idx++))
        part_zip="$OUT_DIR/${BUNDLE_NAME}-part4-${part_idx}-offline-diagnostics.zip"
        /bin/rm -f "$part_zip"
        (cd "$WORK_DIR" && /usr/bin/zip -rq "$part_zip" "${BUNDLE_NAME}/SUMMARY.md" "${BUNDLE_NAME}/manifest.json" "${batch[@]}")
        OUTPUT_ARCHIVES+=("$part_zip")
    fi
}

package_archives() {
    log_msg "Packaging diagnostic archive..."
    local single_zip="$OUT_DIR/${BUNDLE_NAME}.zip"

    /bin/rm -f "$single_zip"
    if ! (cd "$WORK_DIR" && /usr/bin/zip -rq "$single_zip" "$BUNDLE_NAME") || [[ ! -f "$single_zip" ]]; then
        log_warn "Failed to create zip archive at: $single_zip (check folder permissions and free disk space)"
        exit 1
    fi

    if [[ $SPLIT_MB -le 0 ]]; then
        OUTPUT_ARCHIVES+=("$single_zip")
        return 0
    fi

    local max_bytes=$(( SPLIT_MB * 1024 * 1024 ))
    local zip_size
    zip_size="$(/usr/bin/stat -f%z "$single_zip" 2>/dev/null || echo 0)"

    if [[ $zip_size -le $max_bytes ]]; then
        OUTPUT_ARCHIVES+=("$single_zip")
        return 0
    fi

    log_msg "Archive size ($(( zip_size / 1048576 )) MB) exceeds ${SPLIT_MB} MB split threshold; creating split .zip archives..."
    SPLIT_MODE=1
    /bin/rm -f "$single_zip"

    local core_zip="$OUT_DIR/${BUNDLE_NAME}-part1-core.zip"
    local -a core_excludes=("-x" "${BUNDLE_NAME}/logs/unified_full/*")
    local split_off_diag=0 split_shots=0
    /bin/rm -f "$core_zip"
    (cd "$WORK_DIR" && /usr/bin/zip -rq "$core_zip" "$BUNDLE_NAME" "${core_excludes[@]}")

    local core_size
    core_size="$(/usr/bin/stat -f%z "$core_zip" 2>/dev/null || echo 0)"
    if [[ $core_size -gt $max_bytes && -d "$STAGE_DIR/offline_target/diagnostics" ]]; then
        core_excludes+=("-x" "${BUNDLE_NAME}/offline_target/diagnostics/*")
        split_off_diag=1
        /bin/rm -f "$core_zip"
        (cd "$WORK_DIR" && /usr/bin/zip -rq "$core_zip" "$BUNDLE_NAME" "${core_excludes[@]}")
        core_size="$(/usr/bin/stat -f%z "$core_zip" 2>/dev/null || echo 0)"
    fi
    if [[ $core_size -gt $max_bytes && -d "$STAGE_DIR/screenshots" ]]; then
        core_excludes+=("-x" "${BUNDLE_NAME}/screenshots/*")
        split_shots=1
        /bin/rm -f "$core_zip"
        (cd "$WORK_DIR" && /usr/bin/zip -rq "$core_zip" "$BUNDLE_NAME" "${core_excludes[@]}")
    fi
    OUTPUT_ARCHIVES+=("$core_zip")

    typeset -a full_logs=("$STAGE_DIR"/logs/unified_full/*.log(N.))
    local raw_size=0 fl fl_sz
    for fl in "${full_logs[@]}"; do
        fl_sz="$(/usr/bin/stat -f%z "$fl" 2>/dev/null || echo 0)"
        [[ "$fl_sz" == <-> ]] && raw_size=$(( raw_size + fl_sz ))
    done
    if (( raw_size > 0 )); then
        local log_zip="$OUT_DIR/${BUNDLE_NAME}-part2-unified-log.zip"
        /bin/rm -f "$log_zip"
        (cd "$WORK_DIR" && /usr/bin/zip -rq "$log_zip" "${BUNDLE_NAME}/SUMMARY.md" "${BUNDLE_NAME}/manifest.json" "${BUNDLE_NAME}/logs/unified_full")
        local log_zip_size
        log_zip_size="$(/usr/bin/stat -f%z "$log_zip" 2>/dev/null || echo 0)"

        if [[ $log_zip_size -le $max_bytes ]]; then
            OUTPUT_ARCHIVES+=("$log_zip")
        else
            /bin/rm -f "$log_zip"
            local chunk_dir="$WORK_DIR/log_chunks"
            /bin/rm -rf "$chunk_dir"
            /bin/mkdir -p "$chunk_dir"
            local target_mb chunk_mb
            target_mb=$(( SPLIT_MB * 80 / 100 ))
            [[ $target_mb -lt 1 ]] && target_mb=1
            chunk_mb=$(( (raw_size * target_mb) / (log_zip_size + 1) ))
            [[ $chunk_mb -lt 1 ]] && chunk_mb=1
            [[ $chunk_mb -gt $UNIFIED_LOG_CHUNK_MB ]] && chunk_mb=$UNIFIED_LOG_CHUNK_MB
            /bin/cat "${full_logs[@]}" | /usr/bin/split -b "${chunk_mb}m" -a 3 - "$chunk_dir/unified_boot_part_"

            local part_idx=0 cf part_num part_stage part_zip
            for cf in "$chunk_dir"/unified_boot_part_*; do
                [[ -f "$cf" ]] || continue
                ((part_idx++))
                part_num="$(/usr/bin/printf '%03d' "$part_idx")"
                part_stage="$WORK_DIR/chunk_stage_${part_idx}/${BUNDLE_NAME}"
                /bin/mkdir -p "$part_stage/logs/unified_full"
                /bin/cp "$STAGE_DIR/SUMMARY.md" "$STAGE_DIR/manifest.json" "$part_stage/"
                /bin/mv "$cf" "$part_stage/logs/unified_full/unified_boot_full_part${part_num}.log"
                part_zip="$OUT_DIR/${BUNDLE_NAME}-part2-${part_idx}-unified-log.zip"
                /bin/rm -f "$part_zip"
                (cd "$WORK_DIR/chunk_stage_${part_idx}" && /usr/bin/zip -rq "$part_zip" "$BUNDLE_NAME")
                OUTPUT_ARCHIVES+=("$part_zip")
            done
        fi
    fi

    if [[ $split_shots -eq 1 ]]; then
        local shot_zip="$OUT_DIR/${BUNDLE_NAME}-part3-screenshots.zip"
        /bin/rm -f "$shot_zip"
        (cd "$WORK_DIR" && /usr/bin/zip -rq "$shot_zip" "${BUNDLE_NAME}/SUMMARY.md" "${BUNDLE_NAME}/manifest.json" "${BUNDLE_NAME}/screenshots")
        OUTPUT_ARCHIVES+=("$shot_zip")
    fi

    if [[ $split_off_diag -eq 1 ]]; then
        package_split_offline_diagnostics "$max_bytes"
    fi
}

upload_validate_endpoint() {
    local ep="$1"
    ep="${ep%/}"
    if [[ "$ep" == *'@'* || "$ep" == *[[:space:]]* ]]; then
        return 1
    fi
    if [[ "$ep" == https://* && ${#ep} -gt 8 ]]; then
        return 0
    fi
    if [[ "$ep" =~ '^http://(127\.0\.0\.1|localhost)(:[0-9]+)?$' ]]; then
        return 0
    fi
    return 1
}

upload_valid_repo_slug() {
    [[ "$1" =~ '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' && "$1" != *"/."* && "$1" != *"/.." && "$1" != "."* && "$1" != ".."* ]]
}

upload_valid_key_id() {
    [[ "$1" =~ '^[A-Za-z0-9._-]{1,64}$' ]]
}

upload_valid_code() {
    [[ "$1" =~ '^[A-Za-z0-9_-]{6,128}$' ]]
}

upload_parse_github_target() {
    local raw="$1"
    raw="$(print -r -- "$raw" | /usr/bin/sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    if [[ "$raw" =~ '^https?://(www\.)?github\.com/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/(issues|pull)/([0-9]+)(/.*|\?.*|#.*)?$' ]]; then
        UPLOAD_REPO="${match[2]}/${match[3]}"
        UPLOAD_ISSUE="${match[5]}"
        return 0
    fi
    if [[ "$raw" =~ '^([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)#([0-9]+)$' ]]; then
        UPLOAD_REPO="${match[1]}"
        UPLOAD_ISSUE="${match[2]}"
        return 0
    fi
    return 1
}

upload_json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/ }"
    s="${s//$'\r'/ }"
    s="${s//$'\t'/ }"
    print -rn -- "$s"
}

upload_json_str() {
    local json="$1" key="$2"
    print -r -- "$json" | LC_ALL=C /usr/bin/awk -v k="$key" '
    {
        pat = "\"" k "\"[[:space:]]*:[[:space:]]*\""
        if (match($0, pat)) {
            rest = substr($0, RSTART + RLENGTH)
            out = ""
            esc = 0
            for (i = 1; i <= length(rest); i++) {
                ch = substr(rest, i, 1)
                if (esc) {
                    if (ch == "n") out = out "\n"
                    else if (ch == "t") out = out "\t"
                    else out = out ch
                    esc = 0
                } else if (ch == "\\") {
                    esc = 1
                } else if (ch == "\"") {
                    print out
                    exit 0
                } else {
                    out = out ch
                }
            }
        }
    }'
}

upload_json_int() {
    local json="$1" key="$2"
    print -r -- "$json" | LC_ALL=C /usr/bin/awk -v k="$key" '
    {
        pat = "\"" k "\"[[:space:]]*:[[:space:]]*[0-9]+"
        if (match($0, pat)) {
            seg = substr($0, RSTART, RLENGTH)
            sub(/^[^:]*:[[:space:]]*/, "", seg)
            print seg
            exit 0
        }
    }'
}

upload_json_bool() {
    local json="$1" key="$2"
    print -r -- "$json" | LC_ALL=C /usr/bin/awk -v k="$key" '
    {
        pat = "\"" k "\"[[:space:]]*:[[:space:]]*(true|false)"
        if (match($0, pat)) {
            seg = substr($0, RSTART, RLENGTH)
            sub(/^[^:]*:[[:space:]]*/, "", seg)
            print seg
            exit 0
        }
    }'
}

upload_json_int_array_has() {
    local json="$1" key="$2" needle="$3"
    local arr
    arr="$(print -r -- "$json" | /usr/bin/tr '\r\n' '  ' | LC_ALL=C /usr/bin/awk -v k="$key" '
    {
        pat = "\"" k "\"[[:space:]]*:[[:space:]]*\\[[^]]*\\]"
        if (match($0, pat)) {
            seg = substr($0, RSTART, RLENGTH)
            sub(/^[^[]*\[/, "", seg)
            sub(/\].*$/, "", seg)
            gsub(/[[:space:]]/, "", seg)
            print "," seg ","
            exit 0
        }
    }')"
    [[ "$arr" == *",$needle,"* ]]
}

upload_hex_to_bin() {
    local h="$1" i=1 n=${#1} out=""
    while (( i <= n )); do
        out+="\\x${h[i,i+1]}"
        (( i += 2 ))
    done
    print -n -- "$out"
}

upload_u16_be() {
    local v="$1"
    upload_hex_to_bin "$(printf '%04x' "$v")"
}

upload_prepare_pubkey() {
    local dest_pem="$1"
    local src_text=""
    if [[ -n "$UPLOAD_PUBKEY_PATH" ]]; then
        if [[ ! -r "$UPLOAD_PUBKEY_PATH" ]]; then
            print -r -- "Upload error: recipient public key not readable: $UPLOAD_PUBKEY_PATH" >&2
            return 1
        fi
        src_text="$(/bin/cat "$UPLOAD_PUBKEY_PATH")"
    else
        src_text="$UPLOAD_EMBEDDED_PUBKEY"
    fi

    if [[ "$src_text" != *"-----BEGIN PUBLIC KEY-----"* || "$src_text" != *"-----END PUBLIC KEY-----"* ]]; then
        print -r -- "Upload error: recipient public key is not configured in this script." >&2
        print -r -- "Configure the release public key or pass --upload-pubkey /path/to/pub.pem for testing." >&2
        return 1
    fi

    (
        umask 077
        print -r -- "$src_text" | /usr/bin/awk '/^-----BEGIN PUBLIC KEY-----$/,/^-----END PUBLIC KEY-----$/' > "$dest_pem"
    )
    [[ -s "$dest_pem" ]]
}

upload_probe_libressl_oaep() {
    local pub_pem="$1" probe_dir="$2"
    (umask 077; printf '0123456789abcdef' > "$probe_dir/oaep_probe.in")
    if ! /usr/bin/openssl pkeyutl -encrypt -pubin -inkey "$pub_pem" \
        -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256 \
        -in "$probe_dir/oaep_probe.in" -out "$probe_dir/oaep_probe.out" >/dev/null 2>&1; then
        /bin/rm -f "$probe_dir/oaep_probe.in" "$probe_dir/oaep_probe.out"
        print -r -- "Upload error: stock /usr/bin/openssl on this macOS version does not support RSA-OAEP-SHA256 in CLI mode (requires macOS 11+ LibreSSL)." >&2
        print -r -- "Your diagnostic .zip is saved locally. Upload it with PatchCraft Diagnostics.app (supports macOS 10.13+) or https://logs.patchcraft.dev." >&2
        return 1
    fi
    /bin/rm -f "$probe_dir/oaep_probe.in" "$probe_dir/oaep_probe.out"
    return 0
}

upload_encrypt_pcenc() {
    local in_zip="$1" out_pcenc="$2" pub_pem="$3" key_id="$4" content_type="$5" enc_dir="$6"
    local enc_key_hex mac_key_hex iv_hex wrapped_len
    enc_key_hex="$(/usr/bin/openssl rand -hex 32)" || return 1
    mac_key_hex="$(/usr/bin/openssl rand -hex 32)" || return 1
    iv_hex="$(/usr/bin/openssl rand -hex 16)" || return 1

    (
        umask 077
        upload_hex_to_bin "${enc_key_hex}${mac_key_hex}" > "$enc_dir/key_blob.bin"
    )
    if ! /usr/bin/openssl pkeyutl -encrypt -pubin -inkey "$pub_pem" \
        -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256 \
        -in "$enc_dir/key_blob.bin" -out "$enc_dir/wrapped.bin" >/dev/null 2>&1; then
        /bin/rm -f "$enc_dir/key_blob.bin" "$enc_dir/wrapped.bin"
        print -r -- "Upload error: RSA-OAEP-SHA256 key wrap failed." >&2
        return 1
    fi
    /bin/rm -f "$enc_dir/key_blob.bin"

    wrapped_len="$(/usr/bin/stat -f%z "$enc_dir/wrapped.bin" 2>/dev/null || echo 0)"
    if (( wrapped_len < 256 || wrapped_len > 1024 )); then
        /bin/rm -f "$enc_dir/wrapped.bin"
        print -r -- "Upload error: unexpected wrapped key size ($wrapped_len)." >&2
        return 1
    fi

    (
        umask 077
        {
            print -n -- 'PCENC01\x00'
            upload_u16_be 1
            upload_u16_be 1
            upload_u16_be "${#key_id}"
            print -rn -- "$key_id"
            upload_u16_be "${#content_type}"
            print -rn -- "$content_type"
            upload_u16_be "$wrapped_len"
            /bin/cat "$enc_dir/wrapped.bin"
            upload_hex_to_bin "$iv_hex"
        } > "$enc_dir/header.bin"
    )
    /bin/rm -f "$enc_dir/wrapped.bin"

    if ! (umask 077; /usr/bin/openssl enc -aes-256-cbc -K "$enc_key_hex" -iv "$iv_hex" -in "$in_zip" -out "$enc_dir/cipher.bin" >/dev/null 2>&1); then
        /bin/rm -f "$enc_dir/header.bin" "$enc_dir/cipher.bin"
        print -r -- "Upload error: AES-256-CBC encryption failed." >&2
        return 1
    fi

    if ! (umask 077; /bin/cat "$enc_dir/header.bin" "$enc_dir/cipher.bin" | /usr/bin/openssl dgst -sha256 -mac HMAC -macopt "hexkey:${mac_key_hex}" -binary > "$enc_dir/hmac.bin" 2>/dev/null); then
        /bin/rm -f "$enc_dir/header.bin" "$enc_dir/cipher.bin" "$enc_dir/hmac.bin"
        print -r -- "Upload error: HMAC-SHA256 authentication failed." >&2
        return 1
    fi

    (
        umask 077
        /bin/cat "$enc_dir/header.bin" "$enc_dir/cipher.bin" "$enc_dir/hmac.bin" > "$out_pcenc"
    )
    /bin/rm -f "$enc_dir/header.bin" "$enc_dir/cipher.bin" "$enc_dir/hmac.bin"
    [[ -s "$out_pcenc" ]]
}

upload_slice_chunk() {
    local src="$1" dst="$2" idx="$3" chunk_size="$4"
    if (( chunk_size % 1048576 == 0 )); then
        local mb=$(( chunk_size / 1048576 ))
        /bin/dd if="$src" of="$dst" bs=1048576 skip=$(( idx * mb )) count="$mb" 2>/dev/null
    elif (( chunk_size % 1024 == 0 )); then
        local kb=$(( chunk_size / 1024 ))
        /bin/dd if="$src" of="$dst" bs=1024 skip=$(( idx * kb )) count="$kb" 2>/dev/null
    else
        /bin/dd if="$src" of="$dst" bs=1 skip=$(( idx * chunk_size )) count="$chunk_size" 2>/dev/null
    fi
}

upload_http_json() {
    local method="$1" url="$2" body="$3" auth_hdr="$4" out_body="$5"
    local -a curl_args
    curl_args=( -sS --max-time 60 -X "$method" -H "Accept: application/json" -o "$out_body" -w "%{http_code}" )
    if [[ -n "$auth_hdr" ]]; then
        curl_args+=( -H "$auth_hdr" )
    fi
    if [[ -n "$body" ]]; then
        curl_args+=( -H "Content-Type: application/json" --data-raw "$body" )
    fi
    /usr/bin/curl "${curl_args[@]}" "$url"
}

upload_error_summary() {
    local resp_body="$1" http_code="$2"
    local err_msg err_code
    err_msg="$(upload_json_str "$resp_body" "error")"
    err_code="$(upload_json_str "$resp_body" "code")"
    if [[ -n "$err_msg" && -n "$err_code" ]]; then
        print -r -- "$err_msg ($err_code)"
    elif [[ -n "$err_msg" ]]; then
        print -r -- "$err_msg"
    elif [[ -n "$err_code" ]]; then
        print -r -- "$err_code"
    else
        print -r -- "HTTP $http_code"
    fi
}

upload_device_flow_auth() {
    local endpoint="$1" work="$2"
    local start_body http_code start_json sess_id user_code verify_uri interval expires_in
    start_body="{\"client\":\"patchcraft-diagnostics-cli\",\"client_version\":\"$(upload_json_escape "$SCRIPT_VERSION")\"}"
    http_code="$(upload_http_json "POST" "${endpoint}/v1/auth/device/start" "$start_body" "" "$work/auth_start.json")" || {
        print -r -- "Upload error: could not reach ${endpoint}/v1/auth/device/start" >&2
        return 1
    }
    start_json="$(/bin/cat "$work/auth_start.json" 2>/dev/null || echo "")"
    if [[ "$http_code" != "200" ]]; then
        print -r -- "Upload error: GitHub sign-in start failed: $(upload_error_summary "$start_json" "$http_code")" >&2
        return 1
    fi

    sess_id="$(upload_json_str "$start_json" "device_session_id")"
    user_code="$(upload_json_str "$start_json" "user_code")"
    verify_uri="$(upload_json_str "$start_json" "verification_uri")"
    interval="$(upload_json_int "$start_json" "interval")"
    expires_in="$(upload_json_int "$start_json" "expires_in")"
    [[ -z "$interval" || "$interval" -lt 1 ]] && interval=5
    [[ -z "$expires_in" || "$expires_in" -lt 30 ]] && expires_in=900
    if [[ -z "$sess_id" || -z "$user_code" || -z "$verify_uri" ]]; then
        print -r -- "Upload error: incomplete GitHub Device Flow response." >&2
        return 1
    fi

    print -r -- ""
    print -r -- "GitHub Sign-In Required (Device Flow):"
    print -r -- "  1. Open on this Mac, your phone, or another device: $verify_uri"
    print -r -- "  2. Enter one-time code: $user_code"
    print -r -- "Waiting for authorization..."

    local start_ts now_ts poll_body poll_code poll_json poll_status tok login
    start_ts="$(/bin/date +%s)"
    poll_body="{\"device_session_id\":\"$(upload_json_escape "$sess_id")\"}"
    while true; do
        /bin/sleep "$interval"
        now_ts="$(/bin/date +%s)"
        if (( now_ts - start_ts > expires_in )); then
            print -r -- "Upload error: GitHub Device Flow code expired." >&2
            return 1
        fi
        poll_code="$(upload_http_json "POST" "${endpoint}/v1/auth/device/poll" "$poll_body" "" "$work/auth_poll.json")" || continue
        poll_json="$(/bin/cat "$work/auth_poll.json" 2>/dev/null || echo "")"
        if [[ "$poll_code" != "200" ]]; then
            print -r -- "Upload error: GitHub sign-in poll failed: $(upload_error_summary "$poll_json" "$poll_code")" >&2
            return 1
        fi
        poll_status="$(upload_json_str "$poll_json" "status")"
        case "$poll_status" in
            authorized)
                tok="$(upload_json_str "$poll_json" "upload_token")"
                login="$(upload_json_str "$poll_json" "github_login")"
                if [[ -z "$tok" ]]; then
                    print -r -- "Upload error: authorized response missing upload_token." >&2
                    return 1
                fi
                UPLOAD_SESSION_TOKEN="$tok"
                print -r -- "Signed in as @${login:-github-user} (ephemeral session token kept in memory only)."
                return 0
                ;;
            slow_down)
                (( interval += 5 ))
                ;;
            expired_token)
                print -r -- "Upload error: GitHub authorization code expired." >&2
                return 1
                ;;
            access_denied)
                print -r -- "Upload error: GitHub authorization was denied." >&2
                return 1
                ;;
            *)
                ;;
        esac
    done
}

upload_inspect_zip_redacted() {
    local zip_path="$1"
    local entry manifest
    entry="$(/usr/bin/unzip -Z1 "$zip_path" 2>/dev/null | /usr/bin/awk '$0 == "manifest.json" || $0 ~ /^[^\/]+\/manifest\.json$/ { print; exit }')"
    [[ -z "$entry" ]] && return 1
    manifest="$(/usr/bin/unzip -p "$zip_path" "$entry" 2>/dev/null || echo "")"
    local flag
    flag="$(upload_json_bool "$manifest" "identifiers_redacted")"
    if [[ "$flag" == "true" ]]; then
        print -r -- "1"
        return 0
    elif [[ "$flag" == "false" ]]; then
        print -r -- "0"
        return 0
    fi
    return 1
}

cleanup_upload() {
    if [[ -n "${_UPLOAD_WORK_TMP:-}" && -d "$_UPLOAD_WORK_TMP" ]]; then
        /bin/rm -rf "$_UPLOAD_WORK_TMP"
    fi
    _UPLOAD_WORK_TMP=""
}

upload_bundle_file() {
    local zip_path="$1" redacted_flag="$2" stage_text="$3" mac_model="$4"
    if [[ ! -f "$zip_path" ]]; then
        print -r -- "Upload error: bundle archive not found: $zip_path" >&2
        return 1
    fi

    local endpoint="${UPLOAD_ENDPOINT%/}"
    if ! upload_validate_endpoint "$endpoint"; then
        print -r -- "Upload error: endpoint must use HTTPS (or http://127.0.0.1 / localhost): $endpoint" >&2
        return 1
    fi
    if ! upload_valid_key_id "$UPLOAD_KEY_ID"; then
        print -r -- "Upload error: invalid recipient key_id: $UPLOAD_KEY_ID" >&2
        return 1
    fi

    if [[ $UPLOAD_HEALTH -eq 0 ]]; then
        if [[ -n "$UPLOAD_URL" ]]; then
            if ! upload_parse_github_target "$UPLOAD_URL"; then
                print -r -- "Upload error: invalid --upload-url (expected https://github.com/owner/repo/issues/N or owner/repo#N)." >&2
                return 1
            fi
        fi

        if [[ -z "$UPLOAD_CODE" && ( -z "$UPLOAD_REPO" || -z "$UPLOAD_ISSUE" ) ]]; then
            if [[ $NON_INTERACTIVE -eq 0 ]]; then
                local target_in=""
                print -r -- ""
                print -rn -- "Enter GitHub Issue/PR URL (or owner/repo#N), or a maintainer upload code: "
                IFS= read -r target_in
                if upload_parse_github_target "$target_in"; then
                    :
                elif upload_valid_code "$target_in"; then
                    UPLOAD_CODE="$target_in"
                else
                    print -r -- "Upload error: unrecognized GitHub Issue/PR URL or upload code." >&2
                    return 1
                fi
            else
                print -r -- "Upload error: specify --upload-url, --upload-repo + --upload-issue, or --upload-code." >&2
                return 1
            fi
        fi

        if [[ -n "$UPLOAD_CODE" ]]; then
            if ! upload_valid_code "$UPLOAD_CODE"; then
                print -r -- "Upload error: invalid --upload-code format." >&2
                return 1
            fi
        else
            if ! upload_valid_repo_slug "$UPLOAD_REPO" || [[ "$UPLOAD_ISSUE" != <-> || "$UPLOAD_ISSUE" -le 0 ]]; then
                print -r -- "Upload error: invalid GitHub target ($UPLOAD_REPO #$UPLOAD_ISSUE)." >&2
                return 1
            fi
        fi
    else
        if [[ -n "$UPLOAD_REPO" ]] && ! upload_valid_repo_slug "$UPLOAD_REPO"; then
            print -r -- "Upload error: invalid --upload-repo ($UPLOAD_REPO)." >&2
            return 1
        fi
    fi

    _UPLOAD_WORK_TMP="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/patchcraft-upload.XXXXXX")"
    local up_work="$_UPLOAD_WORK_TMP"
    /bin/chmod 700 "$up_work"

    local pub_pem="$up_work/recipient_pub.pem"
    if ! upload_prepare_pubkey "$pub_pem"; then
        cleanup_upload
        return 1
    fi
    if ! upload_probe_libressl_oaep "$pub_pem" "$up_work"; then
        cleanup_upload
        return 1
    fi

    local upload_ct="application/zip"
    local effective_max_bytes="$UPLOAD_MAX_BYTES"
    if [[ $UPLOAD_HEALTH -eq 1 ]]; then
        upload_ct="$HEALTH_AUDIT_CONTENT_TYPE"
        effective_max_bytes="$HEALTH_AUDIT_MAX_BYTES"
        redacted_flag=1
    fi

    # Optional preflight /v1/info (UX limits + early retired-key check)
    local info_code info_json srv_max srv_chunk srv_health_max
    info_code="$(upload_http_json "GET" "${endpoint}/v1/info" "" "" "$up_work/info.json" 2>/dev/null || echo 000)"
    if [[ "$info_code" == "200" ]]; then
        info_json="$(/bin/cat "$up_work/info.json" 2>/dev/null || echo "")"
        srv_max="$(upload_json_int "$info_json" "max_upload_bytes")"
        srv_chunk="$(upload_json_int "$info_json" "chunk_size_bytes")"
        [[ -n "$srv_max" && "$srv_max" -gt 0 ]] && UPLOAD_MAX_BYTES="$srv_max"
        [[ -n "$srv_chunk" && "$srv_chunk" -gt 0 ]] && UPLOAD_CHUNK_BYTES="$srv_chunk"
        if [[ $UPLOAD_HEALTH -eq 1 ]]; then
            srv_health_max="$(upload_json_int "$info_json" "max_bytes")"
            [[ -n "$srv_health_max" && "$srv_health_max" -gt 0 ]] && effective_max_bytes="$srv_health_max"
        else
            effective_max_bytes="$UPLOAD_MAX_BYTES"
        fi
        if [[ "$info_json" == *'"accepted_key_ids"'* && "$info_json" != *"\"$UPLOAD_KEY_ID\""* ]]; then
            print -r -- "Upload error: pinned key '$UPLOAD_KEY_ID' is retired on $endpoint. Download the latest Collect-PatchCraft-Diagnostics.command." >&2
            cleanup_upload
            return 1
        fi
    fi

    local base_name pcenc_name pcenc_path
    base_name="${zip_path:t}"
    pcenc_name="${base_name}.pcenc"
    pcenc_path="$up_work/$pcenc_name"

    print -r -- "Encrypting $base_name locally (.pcenc v1, key $UPLOAD_KEY_ID)..."
    if ! upload_encrypt_pcenc "$zip_path" "$pcenc_path" "$pub_pem" "$UPLOAD_KEY_ID" "$upload_ct" "$up_work"; then
        cleanup_upload
        return 1
    fi

    local total_bytes pcenc_sha
    total_bytes="$(/usr/bin/stat -f%z "$pcenc_path" 2>/dev/null || echo 0)"
    pcenc_sha="$(/usr/bin/shasum -a 256 "$pcenc_path" | /usr/bin/awk '{print $1}')"
    if (( total_bytes <= 0 || total_bytes > effective_max_bytes )); then
        print -r -- "Upload error: encrypted payload size ($total_bytes bytes) exceeds server max ($effective_max_bytes bytes)." >&2
        cleanup_upload
        return 1
    fi

    local auth_hdr=""
    UPLOAD_SESSION_TOKEN=""
    if [[ -n "$UPLOAD_CODE" && $UPLOAD_HEALTH -eq 0 ]]; then
        auth_hdr="X-Upload-Code: $UPLOAD_CODE"
    else
        if ! upload_device_flow_auth "$endpoint" "$up_work"; then
            cleanup_upload
            return 1
        fi
        auth_hdr="Authorization: Bearer $UPLOAD_SESSION_TOKEN"
    fi

    local target_json redacted_json init_body init_code init_json
    if [[ $UPLOAD_HEALTH -eq 1 ]]; then
        if [[ -n "$UPLOAD_REPO" ]]; then
            target_json="{\"type\":\"health_audit\",\"repo\":\"$(upload_json_escape "$UPLOAD_REPO")\"}"
        else
            target_json='{"type":"health_audit"}'
        fi
    elif [[ -n "$UPLOAD_CODE" ]]; then
        target_json='{"type":"upload_code"}'
    else
        target_json="{\"type\":\"github_issue\",\"repo\":\"$(upload_json_escape "$UPLOAD_REPO")\",\"number\":$UPLOAD_ISSUE}"
    fi
    redacted_json="false"
    [[ "$redacted_flag" -eq 1 ]] && redacted_json="true"

    init_body="{\"target\":${target_json},\"filename\":\"$(upload_json_escape "$pcenc_name")\",\"total_bytes\":${total_bytes},\"sha256\":\"${pcenc_sha}\",\"content_type\":\"$(upload_json_escape "$upload_ct")\",\"envelope_version\":1,\"key_id\":\"$(upload_json_escape "$UPLOAD_KEY_ID")\",\"redacted_identifiers\":${redacted_json},\"client\":\"patchcraft-diagnostics-cli\",\"client_version\":\"$(upload_json_escape "$SCRIPT_VERSION")\",\"stage\":\"$(upload_json_escape "$stage_text")\",\"mac_model\":\"$(upload_json_escape "$mac_model")\"}"

    print -r -- "Initializing encrypted upload to $endpoint..."
    init_code="$(upload_http_json "POST" "${endpoint}/v1/uploads" "$init_body" "$auth_hdr" "$up_work/init.json")" || {
        print -r -- "Upload error: failed to initialize upload." >&2
        cleanup_upload
        return 1
    }
    init_json="$(/bin/cat "$up_work/init.json" 2>/dev/null || echo "")"
    if [[ "$init_code" != "200" && "$init_code" != "201" ]]; then
        print -r -- "Upload error: $(upload_error_summary "$init_json" "$init_code")" >&2
        cleanup_upload
        return 1
    fi

    local upload_id chunk_size total_chunks
    upload_id="$(upload_json_str "$init_json" "upload_id")"
    chunk_size="$(upload_json_int "$init_json" "chunk_size_bytes")"
    total_chunks="$(upload_json_int "$init_json" "total_chunks")"
    [[ -z "$chunk_size" || "$chunk_size" -le 0 ]] && chunk_size="$UPLOAD_CHUNK_BYTES"
    if [[ -z "$upload_id" ]]; then
        print -r -- "Upload error: server did not return upload_id." >&2
        cleanup_upload
        return 1
    fi
    if [[ -z "$total_chunks" || "$total_chunks" -le 0 ]]; then
        total_chunks=$(( (total_bytes + chunk_size - 1) / chunk_size ))
    fi

    local idx=0 chunk_file="$up_work/chunk.part" chunk_sha put_code put_json attempt chunk_ok
    while (( idx < total_chunks )); do
        if upload_json_int_array_has "$init_json" "received_chunks" "$idx"; then
            print -r -- "Resuming — chunk $(( idx + 1 ))/$total_chunks already uploaded."
            (( idx++ ))
            continue
        fi
        upload_slice_chunk "$pcenc_path" "$chunk_file" "$idx" "$chunk_size" || {
            print -r -- "Upload error: failed reading chunk $idx." >&2
            cleanup_upload
            return 1
        }
        chunk_sha="$(/usr/bin/shasum -a 256 "$chunk_file" | /usr/bin/awk '{print $1}')"
        chunk_ok=0
        for attempt in 1 2 3; do
            print -r -- "Uploading encrypted chunk $(( idx + 1 ))/$total_chunks (attempt $attempt/3)..."
            put_code="$(/usr/bin/curl -sS --max-time 90 -X PUT \
                -H "$auth_hdr" \
                -H "Content-Type: application/octet-stream" \
                -H "Accept: application/json" \
                -H "X-Chunk-SHA256: $chunk_sha" \
                --data-binary "@$chunk_file" \
                -o "$up_work/put.json" \
                -w "%{http_code}" \
                "${endpoint}/v1/uploads/${upload_id}/chunks/${idx}")" || put_code="000"
            put_json="$(/bin/cat "$up_work/put.json" 2>/dev/null || echo "")"
            if [[ "$put_code" == "200" || "$put_code" == "201" || "$put_code" == "204" ]]; then
                chunk_ok=1
                break
            fi
            if [[ "$put_code" =~ '^4[0-9][0-9]$' && "$put_code" != "408" && "$put_code" != "429" && "$put_json" != *"chunk_checksum_mismatch"* ]]; then
                print -r -- "Upload error on chunk $idx: $(upload_error_summary "$put_json" "$put_code")" >&2
                cleanup_upload
                return 1
            fi
            (( attempt < 3 )) && /bin/sleep "$attempt"
        done
        /bin/rm -f "$chunk_file"
        if (( chunk_ok == 0 )); then
            print -r -- "Upload error: chunk $idx failed after 3 attempts ($(upload_error_summary "$put_json" "$put_code"))." >&2
            cleanup_upload
            return 1
        fi
        (( idx++ ))
    done

    print -r -- "Finalizing upload..."
    local comp_code comp_json ref_id gh_posted gh_url
    comp_code="$(upload_http_json "POST" "${endpoint}/v1/uploads/${upload_id}/complete" "{}" "$auth_hdr" "$up_work/complete.json")" || {
        print -r -- "Upload error: failed to finalize upload." >&2
        cleanup_upload
        return 1
    }
    comp_json="$(/bin/cat "$up_work/complete.json" 2>/dev/null || echo "")"
    if [[ "$comp_code" != "200" && "$comp_code" != "201" ]]; then
        print -r -- "Upload error: finalize failed: $(upload_error_summary "$comp_json" "$comp_code")" >&2
        cleanup_upload
        return 1
    fi

    ref_id="$(upload_json_str "$comp_json" "reference_id")"
    gh_posted="$(upload_json_bool "$comp_json" "github_comment_posted")"
    gh_url="$(upload_json_str "$comp_json" "github_comment_url")"
    cleanup_upload

    print -r -- ""
    print -r -- "Private encrypted upload complete:"
    print -r -- "  UPLOAD_REFERENCE_ID: $ref_id"
    if [[ "$gh_posted" == "true" && -n "$gh_url" ]]; then
        print -r -- "  GitHub comment posted: $gh_url"
    else
        print -r -- "  Share this Upload ID in your GitHub issue or Discord thread: $ref_id"
    fi
    return 0
}

# === Local Health Audit & Optional Weekly LaunchAgent ===

health_audit_window_hours() {
    case "$1" in
        1h) echo 1 ;;
        6h) echo 6 ;;
        24h) echo 24 ;;
        7d) echo 168 ;;
        *) return 1 ;;
    esac
}

# Pure BSD-awk syslog Fault/Error template normalizer and Sandbox denial extractor
# (compatible with macOS 10.13-26 BSD awk; avoids {m,n} interval quantifiers).
# Expects input already scrubbed via REDACT_IDENTIFIERS=1 sanitize_text.
health_audit_analyze_syslog() {
    LC_ALL=C /usr/bin/awk '
    function clean_token(s, max_len) {
        gsub(/[^A-Za-z0-9._:+@\/ -]/, "", s)
        gsub(/[[:space:]]+/, " ", s)
        sub(/^ /, "", s); sub(/ $/, "", s)
        if (length(s) > max_len) s = substr(s, 1, max_len)
        return s
    }
    function classify_sandbox_target(t) {
        sub(/^[[:space:]]+/, "", t)
        sub(/[[:space:]]+$/, "", t)
        if (t == "") return "<NONE>"
        if (t ~ /^\/System\//) return "/System/..."
        if (t ~ /^\/Library\//) return "/Library/..."
        if (t ~ /^\/Applications\//) return "/Applications/..."
        if (t ~ /^\/Users\//) return "/Users/<USER>"
        if (t ~ /^\/private\/var\// || t ~ /^\/var\//) return "/var/..."
        if (t ~ /^\/private\/tmp\// || t ~ /^\/tmp\//) return "/tmp/..."
        if (t ~ /^\/dev\//) return "/dev/..."
        if (t ~ /^(com|org|net|io|dev|apple)\.[A-Za-z0-9._-]+$/) {
            if (length(t) > 64) t = substr(t, 1, 64)
            return t
        }
        return "<OTHER>"
    }
    function normalize_msg(m) {
        gsub(/https?:\/\/[^[:space:]"'"'"'<>()]+/, "<URL>", m)
        gsub(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z][A-Za-z]+/, "<EMAIL>", m)
        gsub(uuid_re, "<UUID>", m)
        gsub(mac_re, "<MAC>", m)
        gsub(ipv4_re, "<IP>", m)
        gsub(/\/[A-Za-z0-9_.+@~-]+(\/[A-Za-z0-9_.+@~-]+)+/, "<PATH>", m)
        gsub(/0[xX][0-9A-Fa-f]+/, "<HEX>", m)
        gsub(/"[^"]*"/, "<STR>", m)
        gsub(/'"'"'[^'"'"']*'"'"'/, "<STR>", m)
        gsub(/[0-9]+/, "<NUM>", m)
        gsub(/[^[:print:]]/, " ", m)
        gsub(/[[:space:]]+/, " ", m)
        sub(/^ /, "", m); sub(/ $/, "", m)
        if (length(m) > 160) m = substr(m, 1, 160)
        return m
    }
    BEGIN {
        h4 = "[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]"
        h8 = h4 h4
        h12 = h8 h4
        uuid_re = h8 "-" h4 "-" h4 "-" h4 "-" h12
        h2 = "[0-9A-Fa-f][0-9A-Fa-f]"
        mac_re = h2 ":" h2 ":" h2 ":" h2 ":" h2 ":" h2
        ipv4_re = "[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+"
        total_faults = 0
        total_errors = 0
        sandbox_total = 0
    }
    {
        if (NF < 8) next
        lvl = $4
        if (lvl != "Fault" && lvl != "Error") next

        # Reconstruct tail after 7 fixed syslog columns:
        # date time thread type activity pid ttl proc: msg
        line = $0
        for (i = 1; i <= 7; i++) {
            sub(/^[[:space:]]*[^[:space:]]+[[:space:]]+/, "", line)
        }
        cpos = index(line, ": ")
        if (cpos <= 1) next
        proc = clean_token(substr(line, 1, cpos - 1), 64)
        msg = substr(line, cpos + 2)
        if (proc == "" || msg == "") next

        sender = ""
        subsystem = ""
        if (substr(msg, 1, 1) == "(") {
            rp = index(msg, ") ")
            if (rp > 2 && rp < 80) {
                sender = clean_token(substr(msg, 2, rp - 2), 64)
                msg = substr(msg, rp + 2)
            }
        }
        if (substr(msg, 1, 1) == "[") {
            rb = index(msg, "] ")
            if (rb > 2 && rb < 100) {
                subsystem = clean_token(substr(msg, 2, rb - 2), 80)
                msg = substr(msg, rb + 2)
            }
        }

        if (lvl == "Fault") total_faults++
        else total_errors++

        # Extract Sandbox denials into allowlisted (process, operation, target_class)
        if (index(msg, "Sandbox: ") > 0 && index(msg, " deny(") > 0) {
            sb = msg
            sub(/^.*Sandbox: /, "", sb)
            sp = sb
            sub(/\(.*/, "", sp)
            sp = clean_token(sp, 64)
            rest = sb
            sub(/^.* deny\([^)]*\)[[:space:]]+/, "", rest)
            nparts = split(rest, sparts, /[[:space:]]+/)
            op = (nparts >= 1) ? clean_token(sparts[1], 48) : "unknown"
            tgt = (nparts >= 2) ? classify_sandbox_target(sparts[2]) : "<NONE>"
            if (sp != "" && op != "") {
                skey = sp "\t" op "\t" tgt
                sbx_counts[skey]++
                sandbox_total++
            }
        }

        tmpl = normalize_msg(msg)
        if (tmpl == "") next
        snd_out = (sender != "") ? sender : "-"
        sub_out = (subsystem != "") ? subsystem : "-"
        key = lvl "\t" proc "\t" snd_out "\t" sub_out "\t" tmpl
        sig_counts[key]++
        if (sig_counts[key] == 1) {
            if (lvl == "Fault") unique_faults++
            else unique_errors++
        }
    }
    END {
        printf "META\t%d\t%d\t%d\t%d\t%d\n", total_faults + 0, total_errors + 0, unique_faults + 0, unique_errors + 0, sandbox_total + 0
        for (k in sig_counts) {
            printf "SIG\t%d\t%s\n", sig_counts[k], k
        }
        for (sk in sbx_counts) {
            printf "SBX\t%d\t%s\n", sbx_counts[sk], sk
        }
    }'
}

# Pure BSD-awk extractor for DiagnosticReports (.ips/.crash/.panic) headers.
# Emits strictly: CRASH\t<count>\t<kind>\t<process>\t<exception>\t<faulting_module>
health_audit_parse_crash_header() {
    local kind="$1"
    LC_ALL=C PCD_CRASH_KIND="$kind" /usr/bin/awk '
    function clean_id(s, max_len) {
        gsub(/[^A-Za-z0-9._()+-]/, " ", s)
        gsub(/[[:space:]]+/, " ", s)
        sub(/^ /, "", s); sub(/ $/, "", s)
        if (length(s) > max_len) s = substr(s, 1, max_len)
        return s
    }
    function json_val(line, key,    p, rest, q) {
        p = index(line, "\"" key "\"")
        if (p == 0) return ""
        rest = substr(line, p + length(key) + 2)
        sub(/^[[:space:]]*:[[:space:]]*"/, "", rest)
        q = index(rest, "\"")
        if (q <= 1) return ""
        return substr(rest, 1, q - 1)
    }
    BEGIN {
        kind = ENVIRON["PCD_CRASH_KIND"]
        proc = ""; exc = ""; sig = ""; mod = ""
    }
    {
        if (proc == "") {
            if ($0 ~ /^Process:[[:space:]]+/) {
                t = $0; sub(/^Process:[[:space:]]+/, "", t); sub(/[[:space:]]*\[.*/, "", t)
                proc = clean_id(t, 64)
            } else if (index($0, "\"procName\"") > 0) {
                proc = clean_id(json_val($0, "procName"), 64)
            } else if (index($0, "\"app_name\"") > 0) {
                proc = clean_id(json_val($0, "app_name"), 64)
            }
        }
        if (exc == "") {
            if ($0 ~ /^Exception Type:[[:space:]]+/) {
                t = $0; sub(/^Exception Type:[[:space:]]+/, "", t)
                exc = clean_id(t, 64)
            } else if (index($0, "\"exception\"") > 0 && index($0, "\"type\"") > 0) {
                exc = clean_id(json_val($0, "type"), 40)
                sig = clean_id(json_val($0, "signal"), 20)
                if (sig != "" && exc != "") exc = exc " (" sig ")"
            }
        }
        if (kind == "panic" && index($0, "panicString") > 0) {
            if (exc == "") exc = "kernel_panic"
            if (proc == "") proc = "kernel"
        }
        if (mod == "") {
            if ($0 ~ /Dependency: com\.[A-Za-z0-9._-]+/ || $0 ~ /kext in backtrace:/) {
                t = $0; sub(/^.*: /, "", t); sub(/[[:space:]].*/, "", t)
                mod = clean_id(t, 64)
            } else if ($0 ~ /^0[[:space:]]+[A-Za-z0-9._-]+[[:space:]]+0x/) {
                split($0, f, /[[:space:]]+/)
                mod = clean_id(f[2], 64)
            } else if (index($0, "\"imageName\"") > 0) {
                mod = clean_id(json_val($0, "imageName"), 64)
            }
        }
    }
    END {
        if (kind == "panic") {
            if (proc == "") proc = "kernel"
            if (exc == "") exc = "kernel_panic"
        }
        if (proc == "") proc = "unknown"
        if (exc == "") exc = "unknown"
        if (mod == "") mod = "unknown"
        printf "%s\t%s\t%s\t%s\n", kind, proc, exc, mod
    }'
}

health_audit_collect_gpus() {
    /usr/sbin/ioreg -l -w0 -c IOPCIDevice 2>/dev/null | LC_ALL=C /usr/bin/awk '
    function le16_hex(raw) {
        if (length(raw) < 4) return ""
        return "0x" tolower(substr(raw, 3, 2) substr(raw, 1, 2))
    }
    function flush_dev() {
        if (cls != "" && substr(cls, 5, 2) == "03" && vid != "" && did != "") {
            v = le16_hex(vid)
            d = le16_hex(did)
            m = model_name
            if (m == "") m = ioname
            gsub(/[^A-Za-z0-9 ._+()\/-]/, "", m)
            if (length(m) > 64) m = substr(m, 1, 64)
            if (m == "") m = "-"
            printf "%s\t%s\t%s\n", v, d, m
        }
    }
    /\+-o / {
        flush_dev()
        vid = ""; did = ""; cls = ""; ioname = ""; model_name = ""
    }
    /"vendor-id" = </ { vid = $0; sub(/.*</, "", vid); sub(/>.*/, "", vid) }
    /"device-id" = </ { did = $0; sub(/.*</, "", did); sub(/>.*/, "", did) }
    /"class-code" = </ { cls = $0; sub(/.*</, "", cls); sub(/>.*/, "", cls) }
    /"IOName" = "/ { ioname = $0; sub(/.*"IOName" = "/, "", ioname); sub(/".*/, "", ioname) }
    /"model" = <"/ { model_name = $0; sub(/.*"model" = <"/, "", model_name); sub(/".*/, "", model_name) }
    END { flush_dev() }'
}

health_audit_dir_default() {
    print -r -- "$REAL_HOME/Library/Logs/PatchCraft/Diagnostics/health-audits"
}

health_schedule_plist_path() {
    print -r -- "$REAL_HOME/Library/LaunchAgents/${HEALTH_SCHEDULE_LABEL}.plist"
}

health_schedule_pinned_script() {
    if [[ "$SCRIPT_PATH" == "/Applications/PatchCraft Diagnostics.app/Contents/Resources/"* ]]; then
        print -r -- "$SCRIPT_PATH"
    else
        print -r -- "$REAL_HOME/Library/Application Support/PatchCraft/Diagnostics/Collect-PatchCraft-Diagnostics.command"
    fi
}

run_schedule_status() {
    local plist_path
    plist_path="$(health_schedule_plist_path)"
    if [[ -f "$plist_path" ]]; then
        print -r -- "HEALTH_SCHEDULE_STATUS: installed"
        print -r -- "HEALTH_SCHEDULE_PLIST: $plist_path"
        print -r -- "HEALTH_AUDITS_DIR: $(health_audit_dir_default)"
    else
        print -r -- "HEALTH_SCHEDULE_STATUS: not_installed"
        print -r -- "HEALTH_SCHEDULE_PLIST: $plist_path"
        print -r -- "HEALTH_AUDITS_DIR: $(health_audit_dir_default)"
    fi
    exit 0
}

run_install_weekly_schedule() {
    local plist_path out_dir pinned_script uid
    plist_path="$(health_schedule_plist_path)"
    out_dir="$(health_audit_dir_default)"
    pinned_script="$(health_schedule_pinned_script)"
    uid="$(/usr/bin/id -u)"

    /bin/mkdir -p "${plist_path:h}" "$out_dir" "${pinned_script:h}"
    if [[ "$pinned_script" != "$SCRIPT_PATH" ]]; then
        /bin/cp "$SCRIPT_PATH" "$pinned_script"
        /bin/chmod 0755 "$pinned_script"
    fi

    cat > "$plist_path" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>${HEALTH_SCHEDULE_LABEL}</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/zsh</string>
		<string>${pinned_script}</string>
		<string>--health-audit</string>
		<string>--health-window</string>
		<string>7d</string>
		<string>--out</string>
		<string>${out_dir}</string>
		<string>--non-interactive</string>
		<string>--no-reveal</string>
	</array>
	<key>StartCalendarInterval</key>
	<dict>
		<key>Weekday</key>
		<integer>0</integer>
		<key>Hour</key>
		<integer>10</integer>
		<key>Minute</key>
		<integer>0</integer>
	</dict>
	<key>LowPriorityIO</key>
	<true/>
	<key>ProcessType</key>
	<string>Background</string>
	<key>RunAtLoad</key>
	<false/>
	<key>StandardOutPath</key>
	<string>${out_dir}/schedule.log</string>
	<key>StandardErrorPath</key>
	<string>${out_dir}/schedule.log</string>
</dict>
</plist>
EOF
    /bin/chmod 0644 "$plist_path"

    /bin/launchctl bootout "gui/${uid}/${HEALTH_SCHEDULE_LABEL}" >/dev/null 2>&1 || \
        /bin/launchctl unload "$plist_path" >/dev/null 2>&1 || true
    /bin/launchctl bootstrap "gui/${uid}" "$plist_path" >/dev/null 2>&1 || \
        /bin/launchctl load -w "$plist_path" >/dev/null 2>&1 || true

    print -r -- "Installed weekly local health-audit schedule (Sundays 10:00, local only; no automatic uploads)."
    print -r -- "HEALTH_SCHEDULE_STATUS: installed"
    print -r -- "HEALTH_SCHEDULE_PLIST: $plist_path"
    print -r -- "HEALTH_AUDITS_DIR: $out_dir"
    exit 0
}

run_uninstall_weekly_schedule() {
    local plist_path uid
    plist_path="$(health_schedule_plist_path)"
    uid="$(/usr/bin/id -u)"

    if [[ -f "$plist_path" ]]; then
        /bin/launchctl bootout "gui/${uid}/${HEALTH_SCHEDULE_LABEL}" >/dev/null 2>&1 || \
            /bin/launchctl unload "$plist_path" >/dev/null 2>&1 || true
        /bin/rm -f "$plist_path"
    fi
    print -r -- "Removed weekly local health-audit schedule."
    print -r -- "HEALTH_SCHEDULE_STATUS: not_installed"
    exit 0
}

run_health_audit() {
    local win_hours
    if ! win_hours="$(health_audit_window_hours "$HEALTH_WINDOW")"; then
        print -r -- "Invalid --health-window '$HEALTH_WINDOW' (expected 1h, 6h, 24h, or 7d)." >&2
        exit 1
    fi

    _HEALTH_CLEANUP_DONE=0
    _HEALTH_WORK_TMP="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/patchcraft-health.XXXXXX")"
    local work_tmp="$_HEALTH_WORK_TMP"
    /bin/chmod 700 "$work_tmp"
    cleanup_health() {
        (( _HEALTH_CLEANUP_DONE )) && return 0
        _HEALTH_CLEANUP_DONE=1
        cleanup_upload
        [[ -n "${_HEALTH_WORK_TMP:-}" && -d "$_HEALTH_WORK_TMP" ]] && /bin/rm -rf "$_HEALTH_WORK_TMP"
    }
    trap cleanup_health EXIT
    trap 'cleanup_health; exit 130' INT
    trap 'cleanup_health; exit 143' TERM

    log_msg "Running local PatchCraft Health Audit (window: $HEALTH_WINDOW, unprivileged)..."

    local reported_model real_model reported_board real_board arch cpu_brand os_ver os_build xnu_rel
    reported_model="$(/usr/sbin/sysctl -n hw.model 2>/dev/null || echo "Unknown")"
    real_model="$(nvram_get_clean "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:oem-product" || echo "")"
    [[ -z "$real_model" ]] && real_model="$reported_model"
    reported_board="$(/usr/sbin/ioreg -l -p IODeviceTree -d 2 2>/dev/null | LC_ALL=C /usr/bin/awk -F'"' '/"board-id"/ {print $4; exit}')"
    real_board="$(nvram_get_clean "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:oem-board" || echo "")"
    [[ -z "$real_board" ]] && real_board="${reported_board:-Unknown}"
    arch="$(/usr/bin/uname -m 2>/dev/null || echo "unknown")"
    cpu_brand="$(/usr/sbin/sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "Unknown")"
    os_ver="$(/usr/bin/sw_vers -productVersion 2>/dev/null || echo "Unknown")"
    os_build="$(/usr/bin/sw_vers -buildVersion 2>/dev/null || echo "Unknown")"
    xnu_rel="$(/usr/bin/uname -r 2>/dev/null || echo "Unknown")"

    local patcher_name="none" patcher_ver="" oc_ver="" root_patched="false" root_patch_ver=""
    local bp_ver oclp_ver manifest_info manifest_path manifest_key
    bp_ver="$(nvram_get_clean "${PATCHER_NVRAM_GUID}:${PATCHER_NVRAM_PREFIX}Version" || echo "")"
    oclp_ver="$(nvram_get_clean "${PATCHER_NVRAM_GUID}:${LEGACY_NVRAM_PREFIX}Version" || echo "")"
    if [[ -n "$bp_ver" ]]; then
        patcher_name="BridgePatcher"
        patcher_ver="$bp_ver"
    elif [[ -n "$oclp_ver" ]]; then
        patcher_name="OpenCore-Legacy-Patcher"
        patcher_ver="$oclp_ver"
    fi
    oc_ver="$(nvram_get_clean "${PATCHER_NVRAM_GUID}:opencore-version" || echo "")"
    if manifest_info="$(root_patch_manifest_of "" 2>/dev/null)"; then
        manifest_path="${manifest_info%%$'\t'*}"
        manifest_key="${manifest_info#*$'\t'}"
        root_patched="true"
        root_patch_ver="$(plist_read_key "$manifest_path" "$manifest_key" || echo "")"
        if [[ "$patcher_name" == "none" && -n "$manifest_key" ]]; then
            patcher_name="$manifest_key"
            patcher_ver="$root_patch_ver"
        fi
    fi

    log_msg "Scanning Unified Log Fault/Error templates for the last $HEALTH_WINDOW..."
    local prev_redact="$REDACT_IDENTIFIERS"
    REDACT_IDENTIFIERS=1
    if [[ -x /usr/bin/log ]]; then
        /usr/bin/log show --style syslog --last "$HEALTH_WINDOW" \
            --predicate 'messageType == 17 OR messageType == 16' 2>/dev/null \
            | sanitize_text \
            | health_audit_analyze_syslog > "$work_tmp/syslog_parsed.tsv" || true
    else
        print -r -- $'META\t0\t0\t0\t0\t0' > "$work_tmp/syslog_parsed.tsv"
    fi
    REDACT_IDENTIFIERS="$prev_redact"

    local total_faults=0 total_errors=0 unique_faults=0 unique_errors=0 sandbox_total=0
    local meta_line
    meta_line="$(/usr/bin/awk -F'\t' '$1=="META"{print $2"\t"$3"\t"$4"\t"$5"\t"$6; exit}' "$work_tmp/syslog_parsed.tsv" 2>/dev/null || echo "")"
    if [[ -n "$meta_line" ]]; then
        IFS=$'\t' read -r total_faults total_errors unique_faults unique_errors sandbox_total <<< "$meta_line"
    fi
    /usr/bin/awk -F'\t' '$1=="SIG"' "$work_tmp/syslog_parsed.tsv" \
        | LC_ALL=C /usr/bin/sort -t$'\t' -k2,2nr \
        | /usr/bin/head -n 40 > "$work_tmp/top_sigs.tsv"
    /usr/bin/awk -F'\t' '$1=="SBX"' "$work_tmp/syslog_parsed.tsv" \
        | LC_ALL=C /usr/bin/sort -t$'\t' -k2,2nr \
        | /usr/bin/head -n 30 > "$work_tmp/top_sbx.tsv"

    log_msg "Summarizing DiagnosticReports headers (last 7 days)..."
    local crash_reports_7d=0 kernel_panics_7d=0
    : > "$work_tmp/crashes_raw.tsv"
    local diag_dir cf cf_kind cf_count=0
    for diag_dir in "/Library/Logs/DiagnosticReports" "$REAL_HOME/Library/Logs/DiagnosticReports"; do
        [[ -d "$diag_dir" ]] || continue
        while IFS= read -r cf; do
            [[ -f "$cf" && ! -L "$cf" && -r "$cf" ]] || continue
            (( cf_count++ ))
            (( cf_count > 100 )) && break
            if [[ "${cf:t}" == *panic* || "${cf:t}" == *.panic ]]; then
                cf_kind="panic"
                (( kernel_panics_7d++ ))
            else
                cf_kind="crash"
                (( crash_reports_7d++ ))
            fi
            /usr/bin/head -n 80 "$cf" 2>/dev/null | health_audit_parse_crash_header "$cf_kind" >> "$work_tmp/crashes_raw.tsv" || true
        done < <(/usr/bin/find "$diag_dir" -maxdepth 2 -type f -mtime -7 \( -name '*.ips' -o -name '*.crash' -o -name '*.panic' \) 2>/dev/null | /usr/bin/head -n 100)
    done
    LC_ALL=C /usr/bin/awk -F'\t' 'NF==4 {c[$0]++} END {for (k in c) printf "%d\t%s\n", c[k], k}' "$work_tmp/crashes_raw.tsv" \
        | LC_ALL=C /usr/bin/sort -t$'\t' -k1,1nr \
        | /usr/bin/head -n 30 > "$work_tmp/top_crashes.tsv"

    health_audit_collect_gpus > "$work_tmp/gpus.tsv" 2>/dev/null || : > "$work_tmp/gpus.tsv"
    /usr/sbin/kextstat -l 2>/dev/null | LC_ALL=C /usr/bin/awk '
        {
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^[A-Za-z0-9_-]+\.[A-Za-z0-9._-]+$/ && $i !~ /^com\.apple\./) {
                    bid = $i
                    ver = (i + 1 <= NF) ? $(i + 1) : ""
                    gsub(/[()]/, "", ver)
                    gsub(/[^A-Za-z0-9._-]/, "", ver)
                    if (ver == "") ver = "-"
                    printf "%s\t%s\n", bid, ver
                    break
                }
            }
        }' | LC_ALL=C /usr/bin/sort -u | /usr/bin/head -n 40 > "$work_tmp/kexts.tsv"

    local out_path="$HEALTH_OUT"
    local model_safe stamp generated_at
    model_safe="$(print -r -- "$real_model" | /usr/bin/tr -cd 'A-Za-z0-9._,-')"
    [[ -z "$model_safe" ]] && model_safe="unknown-model"
    stamp="$(/bin/date -u +%Y%m%d-%H%M%SZ)"
    generated_at="$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)"

    if [[ -z "$out_path" ]]; then
        local dest_dir="$OUT_DIR"
        if [[ -z "$dest_dir" ]]; then
            dest_dir="$(health_audit_dir_default)"
        fi
        /bin/mkdir -p "$dest_dir"
        out_path="${dest_dir}/patchcraft-health-${model_safe}-${stamp}.json"
    elif [[ "$out_path" != "-" ]]; then
        /bin/mkdir -p "${out_path:h}"
    fi

    local json_tmp="$work_tmp/health_audit.json"
    {
        print -r -- "{"
        print -r -- "  \"schema\": \"patchcraft.health_audit.v1\","
        print -r -- "  \"generated_at\": \"$(json_escape "$generated_at")\","
        print -r -- "  \"collector_version\": \"$(json_escape "$SCRIPT_VERSION")\","
        print -r -- "  \"window\": \"$(json_escape "$HEALTH_WINDOW")\","
        print -r -- "  \"window_hours\": ${win_hours},"
        print -r -- "  \"host\": {"
        print -r -- "    \"smbios_model\": \"$(json_escape "$real_model")\","
        print -r -- "    \"board_id\": \"$(json_escape "$real_board")\","
        print -r -- "    \"arch\": \"$(json_escape "$arch")\","
        print -r -- "    \"cpu_brand\": \"$(json_escape "$cpu_brand")\","
        print -r -- "    \"macos_version\": \"$(json_escape "$os_ver")\","
        print -r -- "    \"macos_build\": \"$(json_escape "$os_build")\","
        print -r -- "    \"darwin_release\": \"$(json_escape "$xnu_rel")\","
        print -rn -- "    \"gpus\": ["
        local first=1 gv gd gn
        while IFS=$'\t' read -r gv gd gn; do
            [[ -z "$gv" ]] && continue
            [[ "$gn" == "-" ]] && gn=""
            [[ $first -eq 0 ]] && print -rn -- ","
            print -r -- ""
            print -rn -- "      {\"vendor_id\": \"$(json_escape "$gv")\", \"device_id\": \"$(json_escape "$gd")\", \"name\": \"$(json_escape "$gn")\"}"
            first=0
        done < "$work_tmp/gpus.tsv"
        [[ $first -eq 0 ]] && print -r -- "" && print -rn -- "    "
        print -r -- "]"
        print -r -- "  },"
        print -r -- "  \"patcher\": {"
        print -r -- "    \"name\": \"$(json_escape "$patcher_name")\","
        print -r -- "    \"version\": \"$(json_escape "$patcher_ver")\","
        print -r -- "    \"opencore_version\": \"$(json_escape "$oc_ver")\","
        print -r -- "    \"root_patched\": ${root_patched},"
        print -r -- "    \"root_patcher_version\": \"$(json_escape "$root_patch_ver")\","
        print -rn -- "    \"loaded_patcher_kexts\": ["
        first=1
        local kbid kver
        while IFS=$'\t' read -r kbid kver; do
            [[ -z "$kbid" ]] && continue
            [[ "$kver" == "-" ]] && kver=""
            [[ $first -eq 0 ]] && print -rn -- ","
            print -r -- ""
            print -rn -- "      {\"bundle_id\": \"$(json_escape "$kbid")\", \"version\": \"$(json_escape "$kver")\"}"
            first=0
        done < "$work_tmp/kexts.tsv"
        [[ $first -eq 0 ]] && print -r -- "" && print -rn -- "    "
        print -r -- "]"
        print -r -- "  },"
        print -r -- "  \"summary\": {"
        print -r -- "    \"total_faults\": ${total_faults},"
        print -r -- "    \"total_errors\": ${total_errors},"
        print -r -- "    \"unique_fault_signatures\": ${unique_faults},"
        print -r -- "    \"unique_error_signatures\": ${unique_errors},"
        print -r -- "    \"crash_reports_7d\": ${crash_reports_7d},"
        print -r -- "    \"kernel_panics_7d\": ${kernel_panics_7d},"
        print -r -- "    \"sandbox_denials\": ${sandbox_total}"
        print -r -- "  },"
        print -rn -- "  \"top_log_signatures\": ["
        first=1
        local stag scnt slvl sproc ssnd ssub stmpl ssha srate
        while IFS=$'\t' read -r stag scnt slvl sproc ssnd ssub stmpl; do
            [[ -z "$scnt" ]] && continue
            [[ "$ssnd" == "-" ]] && ssnd=""
            [[ "$ssub" == "-" ]] && ssub=""
            ssha="$(printf '%s|%s|%s|%s|%s' "$slvl" "$sproc" "$ssnd" "$ssub" "$stmpl" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print $1}')"
            srate="$(LC_ALL=C /usr/bin/awk -v c="$scnt" -v h="$win_hours" 'BEGIN { printf "%.1f", c / h }')"
            [[ $first -eq 0 ]] && print -rn -- ","
            print -r -- ""
            print -rn -- "    {\"level\": \"$(json_escape "$slvl")\", \"process\": \"$(json_escape "$sproc")\", \"sender\": \"$(json_escape "$ssnd")\", \"subsystem\": \"$(json_escape "$ssub")\", \"template\": \"$(json_escape "$stmpl")\", \"template_sha256\": \"${ssha}\", \"count\": ${scnt}, \"rate_per_hour\": ${srate}}"
            first=0
        done < "$work_tmp/top_sigs.tsv"
        [[ $first -eq 0 ]] && print -r -- "" && print -rn -- "  "
        print -r -- "],"
        print -rn -- "  \"crashes\": ["
        first=1
        local ccnt ckind cproc cexc cmod
        while IFS=$'\t' read -r ccnt ckind cproc cexc cmod; do
            [[ -z "$ccnt" ]] && continue
            [[ $first -eq 0 ]] && print -rn -- ","
            print -r -- ""
            print -rn -- "    {\"kind\": \"$(json_escape "$ckind")\", \"process\": \"$(json_escape "$cproc")\", \"exception\": \"$(json_escape "$cexc")\", \"faulting_module\": \"$(json_escape "$cmod")\", \"count\": ${ccnt}}"
            first=0
        done < "$work_tmp/top_crashes.tsv"
        [[ $first -eq 0 ]] && print -r -- "" && print -rn -- "  "
        print -r -- "],"
        print -rn -- "  \"sandbox_denials\": ["
        first=1
        local xbtag xbcnt xbproc xbop xbtgt
        while IFS=$'\t' read -r xbtag xbcnt xbproc xbop xbtgt; do
            [[ -z "$xbcnt" ]] && continue
            [[ $first -eq 0 ]] && print -rn -- ","
            print -r -- ""
            print -rn -- "    {\"process\": \"$(json_escape "$xbproc")\", \"operation\": \"$(json_escape "$xbop")\", \"target_class\": \"$(json_escape "$xbtgt")\", \"count\": ${xbcnt}}"
            first=0
        done < "$work_tmp/top_sbx.tsv"
        [[ $first -eq 0 ]] && print -r -- "" && print -rn -- "  "
        print -r -- "]"
        print -r -- "}"
    } > "$json_tmp"

    local json_bytes
    json_bytes="$(/usr/bin/stat -f%z "$json_tmp" 2>/dev/null || echo 0)"
    if (( json_bytes > HEALTH_AUDIT_MAX_BYTES )); then
        print -r -- "Health audit JSON ($json_bytes bytes) exceeded hard limit ($HEALTH_AUDIT_MAX_BYTES bytes)." >&2
        exit 1
    fi

    if [[ "$out_path" == "-" ]]; then
        /bin/cat "$json_tmp"
    else
        /bin/cp "$json_tmp" "$out_path"
        /bin/chmod 0644 "$out_path"
        # Retain at most 8 local audits when writing into the default scheduled health-audits directory
        if [[ "${out_path:h}" == "$(health_audit_dir_default)" ]]; then
            local -a old_audits=("${out_path:h}"/patchcraft-health-*.json(N.om))
            if (( ${#old_audits[@]} > 8 )); then
                local oi
                for (( oi=9; oi<=${#old_audits[@]}; oi++ )); do
                    /bin/rm -f "${old_audits[$oi]}" 2>/dev/null || true
                done
            fi
        fi
        log_msg "Health audit saved (${json_bytes} bytes): $out_path"
        log_msg "Summary: faults=${total_faults} (${unique_faults} unique), errors=${total_errors} (${unique_errors} unique), crashes_7d=${crash_reports_7d}, panics_7d=${kernel_panics_7d}, sandbox_denials=${sandbox_total}"
        print -r -- "OUTPUT_HEALTH_JSON: $out_path"
        [[ -n "$PROGRESS_LOG" ]] && print -r -- "OUTPUT_HEALTH_JSON: $out_path" >> "$PROGRESS_LOG" 2>/dev/null || true
    fi

    if [[ $UPLOAD_HEALTH -eq 1 && "$out_path" != "-" ]]; then
        if ! upload_bundle_file "$out_path" 1 "health-audit-${HEALTH_WINDOW}" "$real_model"; then
            exit 1
        fi
    fi

    exit 0
}

main() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --privileged-helper)
                run_privileged_helper "${2:-}" "${3:-}" "${4:-}" "${5:-}" "${6:-1}"
                exit 0
                ;;
            --out)
                OUT_DIR="${2:-}"
                shift 2
                ;;
            --target)
                TARGET_VOL="${2:-}"
                shift 2
                ;;
            --efi)
                EXTRA_EFIS+=("${2:-}")
                shift 2
                ;;
            --attach)
                ATTACH_FILES+=("${2:-}")
                shift 2
                ;;
            --stage)
                ISSUE_STAGE="${2:-}"
                shift 2
                ;;
            --note)
                ISSUE_NOTE="${2:-}"
                shift 2
                ;;
            --screenshot-mode)
                SCREENSHOT_MODE="${2:-ask}"
                shift 2
                ;;
            --no-screenshots)
                SCREENSHOT_MODE="none"
                shift
                ;;
            --sudo)
                SUDO_MODE="yes"
                shift
                ;;
            --no-sudo)
                SUDO_MODE="no"
                shift
                ;;
            --log-window)
                LOG_WINDOW="${2:-boot}"
                shift 2
                ;;
            --no-unified-log)
                INCLUDE_UNIFIED_LOG=0
                shift
                ;;
            --sysdiagnose)
                INCLUDE_SYSDIAGNOSE=1
                shift
                ;;
            --split-mb|--max-zip-mb)
                SPLIT_MB="${2:-24}"
                if [[ "$SPLIT_MB" != <-> ]]; then
                    print -r -- "Invalid $1 value: $SPLIT_MB (must be a non-negative integer)" >&2
                    exit 1
                fi
                shift 2
                ;;
            --no-split)
                SPLIT_MB=0
                shift
                ;;
            --redact-identifiers)
                REDACT_IDENTIFIERS=1
                shift
                ;;
            --options-file)
                parse_options_file "${2:-}"
                shift 2
                ;;
            --opencore-logs-only)
                OPENCORE_LOGS_ONLY_DIR="${2:-}"
                shift 2
                ;;
            --opencore-logs-owner)
                OPENCORE_LOGS_OWNER="${2:-}"
                shift 2
                ;;
            --non-interactive|--yes)
                NON_INTERACTIVE=1
                shift
                ;;
            --no-reveal)
                REVEAL_OUTPUT=0
                shift
                ;;
            --terminal)
                FORCE_TERMINAL=1
                shift
                ;;
            --upload)
                UPLOAD_ENABLED=1
                SPLIT_MB=0
                shift
                ;;
            --upload-file)
                UPLOAD_FILE="${2:-}"
                UPLOAD_ENABLED=1
                shift 2
                ;;
            --upload-url)
                UPLOAD_URL="${2:-}"
                UPLOAD_ENABLED=1
                SPLIT_MB=0
                shift 2
                ;;
            --upload-repo)
                UPLOAD_REPO="${2:-}"
                shift 2
                ;;
            --upload-issue)
                UPLOAD_ISSUE="${2:-}"
                shift 2
                ;;
            --upload-code)
                UPLOAD_CODE="${2:-}"
                UPLOAD_ENABLED=1
                SPLIT_MB=0
                shift 2
                ;;
            --upload-endpoint)
                UPLOAD_ENDPOINT="${2:-}"
                shift 2
                ;;
            --upload-pubkey)
                UPLOAD_PUBKEY_PATH="${2:-}"
                shift 2
                ;;
            --upload-key-id)
                UPLOAD_KEY_ID="${2:-}"
                shift 2
                ;;
            --health-audit)
                HEALTH_AUDIT_MODE=1
                shift
                ;;
            --health-window)
                HEALTH_WINDOW="${2:-24h}"
                shift 2
                ;;
            --health-out)
                HEALTH_OUT="${2:-}"
                shift 2
                ;;
            --upload-health)
                UPLOAD_HEALTH=1
                HEALTH_AUDIT_MODE=1
                shift
                ;;
            --install-weekly-schedule)
                HEALTH_SCHEDULE_ACTION="install"
                shift
                ;;
            --uninstall-weekly-schedule)
                HEALTH_SCHEDULE_ACTION="uninstall"
                shift
                ;;
            --schedule-status)
                HEALTH_SCHEDULE_ACTION="status"
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                print -r -- "Unknown argument: $1" >&2
                usage >&2
                exit 1
                ;;
        esac
    done

    if [[ -n "$HEALTH_SCHEDULE_ACTION" ]]; then
        case "$HEALTH_SCHEDULE_ACTION" in
            install) run_install_weekly_schedule ;;
            uninstall) run_uninstall_weekly_schedule ;;
            status) run_schedule_status ;;
        esac
    fi

    if [[ $HEALTH_AUDIT_MODE -eq 1 ]]; then
        run_health_audit
    fi

    if [[ -n "$OPENCORE_LOGS_ONLY_DIR" ]]; then
        run_opencore_logs_only "$OPENCORE_LOGS_ONLY_DIR"
    fi

    if [[ -n "$UPLOAD_FILE" ]]; then
        trap cleanup_upload EXIT
        trap 'cleanup_upload; exit 130' INT
        trap 'cleanup_upload; exit 143' TERM
        local standalone_model standalone_redacted
        standalone_model="$(nvram_get_clean "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:oem-product" || /usr/sbin/sysctl -n hw.model 2>/dev/null || echo "unknown-model")"
        standalone_redacted="$REDACT_IDENTIFIERS"
        if [[ $standalone_redacted -eq 0 ]]; then
            local detected_red
            detected_red="$(upload_inspect_zip_redacted "$UPLOAD_FILE" 2>/dev/null || echo "")"
            [[ "$detected_red" == "1" ]] && standalone_redacted=1
        fi
        upload_bundle_file "$UPLOAD_FILE" "$standalone_redacted" "$ISSUE_STAGE" "$standalone_model"
        exit $?
    fi

    detect_environment

    local model_id model_safe stamp
    model_id="$(nvram_get_clean "4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:oem-product" || /usr/sbin/sysctl -n hw.model 2>/dev/null || echo "unknown-model")"
    model_safe="$(print -r -- "$model_id" | /usr/bin/tr -cd 'A-Za-z0-9._,-')"
    [[ -z "$model_safe" ]] && model_safe="unknown-model"
    stamp="$(/bin/date +%Y%m%d-%H%M%S)"
    BUNDLE_NAME="patchcraft-diag-${model_safe}-${stamp}"

    if [[ -z "$OUT_DIR" ]]; then
        if [[ $IS_RECOVERY -eq 0 && -d "$REAL_HOME/Desktop" && -w "$REAL_HOME/Desktop" ]]; then
            OUT_DIR="$REAL_HOME/Desktop"
        elif [[ -w "$SCRIPT_DIR" ]]; then
            OUT_DIR="$SCRIPT_DIR"
        elif [[ -w "$REAL_HOME" ]]; then
            OUT_DIR="$REAL_HOME"
        else
            OUT_DIR="/tmp"
        fi
    fi
    /bin/mkdir -p "$OUT_DIR"

    WORK_DIR="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/patchcraft-diag-work.XXXXXX")"
    STAGE_DIR="$WORK_DIR/$BUNDLE_NAME"
    /bin/mkdir -p "$STAGE_DIR"
    LOG_FILE="$STAGE_DIR/collection.log"
    : > "$LOG_FILE"

    _MAIN_CLEANUP_DONE=0
    cleanup_main() {
        (( _MAIN_CLEANUP_DONE )) && return 0
        _MAIN_CLEANUP_DONE=1
        cleanup_upload
        if [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]]; then
            /bin/chmod -R u+w "$WORK_DIR" 2>/dev/null || true
            /bin/rm -rf "$WORK_DIR"
        fi
    }
    trap cleanup_main EXIT
    trap 'cleanup_main; exit 130' INT
    trap 'cleanup_main; exit 143' TERM

    log_msg "PatchCraft Diagnostic Collector v${SCRIPT_VERSION}"
    log_msg "Host model: $model_id | Output directory: $OUT_DIR"

    prompt_issue_context
    prompt_panic_volume
    run_optional_elevation
    collect_screenshots
    collect_hardware
    collect_system_state
    collect_patcher_state
    collect_efi
    collect_crash_and_var_logs
    collect_unified_logs
    collect_t2_boot_signals
    collect_installer_stage_state
    collect_offline_target
    collect_t2_research
    collect_optional_sysdiagnose

    if [[ -f "$LOG_FILE" ]]; then
        sanitize_text < "$LOG_FILE" > "${LOG_FILE}.clean" && /bin/mv "${LOG_FILE}.clean" "$LOG_FILE"
    fi

    generate_summary_and_manifest
    package_archives

    if [[ -n "$OWNER_UID_GID" && $EUID -eq 0 ]]; then
        local own_arch
        for own_arch in "${OUTPUT_ARCHIVES[@]}"; do
            [[ -f "$own_arch" ]] && /usr/sbin/chown "$OWNER_UID_GID" "$own_arch" 2>/dev/null || true
        done
    fi

    print -r -- ""
    print -r -- "Diagnostic bundle ready:"
    local arch sz_human
    for arch in "${OUTPUT_ARCHIVES[@]}"; do
        sz_human="$(/bin/ls -lh "$arch" 2>/dev/null | LC_ALL=C /usr/bin/awk '{print $5}')"
        print -r -- "  $arch ($sz_human)"
        print -r -- "OUTPUT_ARCHIVE: $arch"
    done
    print -r -- ""
    print -r -- "Captured:"
    print -r -- "  - Hardware specs + sanitized IORegistry XML"
    print -r -- "  - OS, SIP/AMFI, NVRAM, disks/APFS, kexts, launch items"
    print -r -- "  - Patcher logs: $APP_LOG_COUNT | EFI trees: $EFI_COUNT | OpenCore/Lilu logs: $OC_LOG_COUNT"
    print -r -- "  - Diagnostic/panic reports: $PANIC_COUNT | /var/log files: $VAR_LOG_COUNT"
    print -r -- "  - Screenshots: $SCREENSHOT_COUNT captured, $ATTACHED_COUNT attached"
    if [[ ${#QUICK_HEALTH_NOTES[@]} -gt 0 ]]; then
        print -r -- ""
        print -r -- "Quick Health Checks:"
        local hc_item
        for hc_item in "${QUICK_HEALTH_NOTES[@]}"; do
            print -r -- "  ! $hc_item"
        done
    fi
    if [[ $SPLIT_MODE -eq 1 ]]; then
        print -r -- ""
        print -r -- "Bundle exceeded ${SPLIT_MB} MB, so it was split into ${#OUTPUT_ARCHIVES[@]} GitHub-uploadable .zip files."
        print -r -- "Attach ALL generated .zip files to your GitHub issue."
    else
        local final_sz
        final_sz="$(/usr/bin/stat -f%z "${OUTPUT_ARCHIVES[1]}" 2>/dev/null || echo 0)"
        if [[ $final_sz -gt 26214400 ]]; then
            print -r -- ""
            print -r -- "Note: Archive exceeds GitHub's 25 MB direct attachment limit."
            print -r -- "Upload via a file-sharing link, or re-run without --no-split to split into <=24 MB parts."
        fi
    fi
    print -r -- ""
    if [[ $REDACT_IDENTIFIERS -eq 1 ]]; then
        print -r -- "Privacy: hardware identifiers, MAC addresses, Wi-Fi SSIDs, emails and"
        print -r -- "/Users/<username> paths were automatically redacted (--redact-identifiers)."
    else
        print -r -- "Privacy: MAC addresses, Wi-Fi SSIDs, emails and /Users/<username> paths were"
        print -r -- "automatically redacted. Serial numbers, MLB, ROM and UUIDs are included, so share"
        print -r -- "the bundle privately."
    fi
    print -r -- "You can unzip and inspect the bundle before uploading."

    if [[ $UPLOAD_ENABLED -eq 1 && ${#OUTPUT_ARCHIVES[@]} -gt 0 ]]; then
        print -r -- ""
        if ! upload_bundle_file "${OUTPUT_ARCHIVES[1]}" "$REDACT_IDENTIFIERS" "$ISSUE_STAGE" "$model_id"; then
            print -r -- "Local archive remains saved at: ${OUTPUT_ARCHIVES[1]}" >&2
            exit 1
        fi
    fi

    if [[ $REVEAL_OUTPUT -eq 1 && $HAS_GUI -eq 1 && ${#OUTPUT_ARCHIVES[@]} -gt 0 ]]; then
        /usr/bin/open --reveal "${OUTPUT_ARCHIVES[1]}" 2>/dev/null || true
        if [[ $USE_DIALOGS -eq 1 ]]; then
            local privacy_note
            if [[ $REDACT_IDENTIFIERS -eq 1 ]]; then
                privacy_note="Hardware identifiers and personal data (serial numbers, MLB, ROM, UUIDs, MAC addresses, Wi-Fi SSIDs, emails, usernames) were automatically redacted."
            else
                privacy_note="Personal identifiers (MAC addresses, Wi-Fi SSIDs, emails, usernames) were automatically redacted. Serial numbers, MLB, ROM and UUIDs are included, so share the bundle privately."
            fi
            local done_msg="Diagnostic collection complete.

Saved to:
${OUTPUT_ARCHIVES[1]}

${privacy_note} Attach the generated .zip file(s) to your GitHub issue."
            /usr/bin/osascript - "$done_msg" <<'APPLESCRIPT' >/dev/null 2>&1 || true
on run argv
    activate
    display dialog (item 1 of argv) with title "PatchCraft Diagnostics Complete" buttons {"OK"} default button "OK"
end run
APPLESCRIPT
        fi
    fi
}

main "$@"
