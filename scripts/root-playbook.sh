#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"

# Everything the script downloads/builds lives here (build/ is gitignored).
ROOT_DIR="${PLAYBOOK_ROOT_DIR:-${REPO_DIR}/build/playbook-root}"
FW_DIR_OVERRIDE="${PLAYBOOK_FIRMWARE_DIR:-}"
SSH_KEY_OVERRIDE="${PLAYBOOK_SSH_KEY:-}"
BAR_FILE_OVERRIDE="${PLAYBOOK_BAR:-}"
FW_DIR=""
TOOLS_DIR=""
PSYDEN_DIR=""
SSH_DIR=""
BACKUP_DIR=""
SPLIT_DIR=""
SSH_KEY=""
BAR_FILE=""

# QNX PPS display object. power_brain owns it and accepts signed 32-bit
# timeout values in seconds, so INT32_MAX is an effectively-infinite timeout.
PPS_DISPLAY="/pps/services/power/display"
KEEP_AWAKE_TIMEOUT="2147483647"

DEVICE_IP="${PLAYBOOK_DEVICE_IP:-169.254.0.1}"
DEVICE_PASSWORD="${PLAYBOOK_DEVICE_PASSWORD:-}"
ASSUME_YES=0
SKIP_OFFICIAL=0
TOOLS_ONLY=0
DRY_RUN=0

configure_dirs() {
    FW_DIR="${FW_DIR_OVERRIDE:-${ROOT_DIR}/firmware}"
    TOOLS_DIR="${ROOT_DIR}/tools"
    PSYDEN_DIR="${ROOT_DIR}/psyden"
    SSH_DIR="${ROOT_DIR}/ssh"
    BACKUP_DIR="${ROOT_DIR}/device-backup"
    SPLIT_DIR="${ROOT_DIR}/split"
    SSH_KEY="${SSH_KEY_OVERRIDE:-${SSH_DIR}/playbook_rsa}"
    BAR_FILE="${BAR_FILE_OVERRIDE:-}"
}

OFFICIAL_NAME="PlayBook_2.1.0.1917_R1315.signed"
OFFICIAL_MD5="794ec09697a45379711cd82e01682a0c"
OFFICIAL_URL="https://archive.org/download/playbook-root-downgrade-1.0/2.1.0.1917/Official/${OFFICIAL_NAME}"

ROOT_EXE_NAME="PlayBook_2.1.0.1917_ROOT_V1.4.EXE"
ROOT_EXE_MD5="1897c3fa211bcef627c5afe65b72303a"
ROOT_EXE_URL="https://archive.org/download/PlayBook-ROOT-patch/${ROOT_EXE_NAME}"

BB10MT_URL="https://bb10.root.sx/downloads/v3root.zip"
BB10MT_SHA256="12752292724509474d3991af666c327050b246ca3a19cd1156286bf8c70fbae8"

PSYDEN_BASE_URL="https://archive.org/download/PlayBook-ROOT-patch"
PSYDEN_FILES=(
    "PlayBook-root-setup-V3.py:bfd938db67ba725cba56821999695f4e"
    "BerryShell-V2.py:dc9f905becc160f638a0c23409bcf24e"
    "QCL.py:bb721511267b8a9e27195a17e0649dcd"
)

usage() {
    cat <<'EOF'
Usage: ./scripts/root-playbook.sh <command> [options]

Root a BlackBerry PlayBook from Linux using Psyden's 2.1.0.1917 ROOT V1.4
image. This is the only way to install unsigned BARs.

The flashes ERASE the tablet. The root is tethered: after every reboot you must
enable Development Mode and run the "root" command again.

Commands:
  check             Verify host dependencies and free disk space
  check-device      Verify images, USB connection, and bootrom access before flashing
  download          Download and checksum-verify images, tools, and root scripts
  status            Show which artifacts are present
  info              Run bb10mt info (device must be in bootrom/off state)
  split             Split the ROOT V1.4 .EXE into a flashable .signed image
  flash-official    Flash the official 2.1.0.1917 image (optional but recommended)
  flash-root        Split (if needed) and flash Psyden's ROOT V1.4 image
  root              Run PlayBook-root-setup-V3.py (Development Mode must be on)
  ssh-key           Generate/install a 4096-bit RSA key via qconn and test SSH
  harden            Disable qconn:9090, lock down sshd, fix root-kit permissions
  install           Install an unsigned BAR via the Development Mode web installer
  keep-awake        Disable display dimming/timeouts so the screen stays lit
  restore-display   Restore the PlayBook's default display timeouts
  all               Guided: download, flash, root, install key, harden

Options:
  --firmware-dir <dir>    Where the .signed/.EXE images live (default: build/playbook-root/firmware)
  --root-dir <dir>        Working directory (default: build/playbook-root)
  --device-ip <ip>        PlayBook IP (default: 169.254.0.1 over USB)
  --device-password <pw>  Device password/PIN (or set PLAYBOOK_DEVICE_PASSWORD)
  --ssh-key <file>        Private key to create/use (default: build/playbook-root/ssh/playbook_rsa)
  --bar <file>            BAR to install (or set PLAYBOOK_BAR)
  --skip-official         With "all", skip the official firmware flash
  --tools-only            With "download", skip the two firmware images
  --dry-run               Print destructive/device actions instead of running them
  -y, --yes               Skip the ERASE confirmation prompts
  -h, --help              Show this help

Environment:
  PLAYBOOK_ROOT_DIR       Working directory
  PLAYBOOK_FIRMWARE_DIR   Firmware directory
  PLAYBOOK_DEVICE_IP      Device IP
  PLAYBOOK_DEVICE_PASSWORD  Device password/PIN
  PLAYBOOK_SSH_KEY        SSH private key path
  PLAYBOOK_OFFICIAL_IMAGE Local official .signed image (skips download)
  PLAYBOOK_ROOT_IMAGE     Local ROOT V1.4 .EXE (skips download)
  PLAYBOOK_BB10MT_ZIP     Local v3root.zip (skips download)
  PLAYBOOK_BB10MT         Local bb10mt binary (used for testing)

Requirements:
  Linux x86_64, libfuse2, liblzo2, libusb, curl, unzip, python3, openssl,
  openssh-client. About 5 GB free disk space. A udev rule for USB vendor 0fca
  is recommended. A fully charged PlayBook: charge it from the wall charger
  first, because PC USB power cannot charge it while it is on.

Procedure (what "all" does):
  0. Start with the PlayBook fully charged from its wall charger
  1. Download and verify official 2.1.0.1917 + ROOT V1.4 + tools
  2. Flash official 2.1.0.1917
  3. Flash ROOT V1.4
  4. Enable Settings > Security > Development Mode and USB "Connect to Mac"
  5. Run the root setup over USB
  6. Install an SSH key via the temporary qconn:9090 door
  7. Harden the root image (qconn off, key-only SSH, permissions)

After a reboot: enable Development Mode, then run:
  ./scripts/root-playbook.sh root
  ./scripts/root-playbook.sh ssh-key
  ./scripts/root-playbook.sh keep-awake   # keep the clock screen lit

The keep-awake command writes the QNX display PPS object directly. It needs
root SSH (run root and ssh-key first) and takes effect immediately.
EOF
}

log()  { printf '==> %s\n' "$*" >&2; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

need_value() {
    [[ $# -ge 2 && -n "$2" ]] || die "Missing value for $1"
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --firmware-dir)   need_value "$@"; FW_DIR_OVERRIDE="$2"; shift 2 ;;
            --root-dir)       need_value "$@"; ROOT_DIR="$2"; shift 2 ;;
            --device-ip)      need_value "$@"; DEVICE_IP="$2"; shift 2 ;;
            --device-password) need_value "$@"; DEVICE_PASSWORD="$2"; shift 2 ;;
            --ssh-key)        need_value "$@"; SSH_KEY_OVERRIDE="$2"; shift 2 ;;
            --bar)            need_value "$@"; BAR_FILE_OVERRIDE="$2"; shift 2 ;;
            --skip-official)  SKIP_OFFICIAL=1; shift ;;
            --tools-only)     TOOLS_ONLY=1; shift ;;
            --dry-run)        DRY_RUN=1; shift ;;
            -y|--yes)         ASSUME_YES=1; shift ;;
            -h|--help)        usage; exit 0 ;;
            -*)               die "Unknown option: $1 (use --help)" ;;
            *)                die "Unexpected argument: $1" ;;
        esac
    done
}

official_image() {
    printf '%s\n' "${PLAYBOOK_OFFICIAL_IMAGE:-${FW_DIR}/${OFFICIAL_NAME}}"
}

root_image() {
    printf '%s\n' "${PLAYBOOK_ROOT_IMAGE:-${FW_DIR}/${ROOT_EXE_NAME}}"
}

bb10mt_bin() {
    printf '%s\n' "${PLAYBOOK_BB10MT:-${TOOLS_DIR}/bb10mt}"
}

find_lib() {
    local soname="$1" p
    for p in "/lib/x86_64-linux-gnu/${soname}" \
             "/usr/lib/x86_64-linux-gnu/${soname}" \
             "/lib64/${soname}" \
             "/usr/lib64/${soname}"; do
        [[ -e "$p" ]] && { printf '%s\n' "$p"; return 0; }
    done
    if command -v ldconfig >/dev/null 2>&1; then
        p="$(ldconfig -p 2>/dev/null | awk -v n="$soname" '$1 == n {print $NF; exit}')"
        [[ -n "$p" && -e "$p" ]] && { printf '%s\n' "$p"; return 0; }
    fi
    return 1
}

find_liblzo2() { find_lib liblzo2.so.2; }
find_libusb()  { find_lib libusb-1.0.so.0; }
find_libfuse() { find_lib libfuse.so.2; }

md5_of() {
    md5sum "$1" | awk '{print $1}'
}

# Make a local override visible under the canonical artifact name, so later
# commands (split/flash/status) work without re-exporting the environment.
link_into() {
    local src="$1" dest="$2" abs_src abs_dest
    abs_src="$(readlink -f "$src")"
    abs_dest="$(readlink -f "$dest" 2>/dev/null || printf '%s' "$dest")"
    [[ "$abs_src" == "$abs_dest" ]] && return 0
    mkdir -p "$(dirname "$dest")"
    ln -sfn "$abs_src" "$dest"
}

download_md5() {
    local url="$1" dest="$2" expected="$3"
    if [[ -f "$dest" ]]; then
        if [[ "$(md5_of "$dest")" == "$expected" ]]; then
            log "Have $(basename "$dest")"
            return 0
        fi
        warn "Checksum mismatch for $(basename "$dest"); re-downloading"
        rm -f "$dest"
    fi
    local part="${dest}.part"
    mkdir -p "$(dirname "$dest")"
    log "Downloading $(basename "$dest")"
    curl -fL --retry 5 --retry-delay 2 -C - -o "$part" "$url"
    local actual
    actual="$(md5_of "$part")"
    if [[ "$actual" != "$expected" ]]; then
        rm -f "$part"
        die "Checksum mismatch for $(basename "$dest"): expected ${expected}, got ${actual}"
    fi
    mv -f "$part" "$dest"
}

download_sha256() {
    local url="$1" dest="$2" expected="$3"
    if [[ -f "$dest" ]]; then
        if [[ "$(sha256sum "$dest" | awk '{print $1}')" == "$expected" ]]; then
            log "Have $(basename "$dest")"
            return 0
        fi
        warn "Checksum mismatch for $(basename "$dest"); re-downloading"
        rm -f "$dest"
    fi
    local part="${dest}.part"
    mkdir -p "$(dirname "$dest")"
    log "Downloading $(basename "$dest")"
    curl -fL --retry 5 --retry-delay 2 -C - -o "$part" "$url"
    local actual
    actual="$(sha256sum "$part" | awk '{print $1}')"
    if [[ "$actual" != "$expected" ]]; then
        rm -f "$part"
        die "Checksum mismatch for $(basename "$dest"). If bb10.root.sx updated the file, set PLAYBOOK_BB10MT_ZIP to a local copy or update BB10MT_SHA256 in this script."
    fi
    mv -f "$part" "$dest"
}

check_host() {
    local need_flash="${1:-1}"
    [[ "$(uname -s)" == "Linux" ]] || die "This procedure is Linux-only (the bb10mt binary is a Linux x86_64 build)."
    [[ "$(uname -m)" == "x86_64" ]] || die "This script needs an x86_64 host; bb10mt is an x86_64 binary."

    local cmd missing=0
    for cmd in curl unzip md5sum sha256sum python3 openssl ssh-keygen ssh scp timeout; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            warn "Missing required command: $cmd"
            missing=1
        fi
    done
    [[ "$missing" -eq 0 ]] || die "Install the missing commands and re-run."

    python3 - <<'PY' || die "Python 3.8 or newer is required."
import sys
raise SystemExit(0 if sys.version_info >= (3, 8) else 1)
PY

    mkdir -p "$ROOT_DIR"

    if [[ "$need_flash" -eq 0 ]]; then
        log "Host check passed."
        return 0
    fi

    if ! find_liblzo2 >/dev/null; then
        die "liblzo2.so.2 is required by bb10mt. Install liblzo2 (for example: sudo apt install liblzo2-2)."
    fi
    if ! find_libusb >/dev/null; then
        die "libusb-1.0.so.0 is required by bb10mt. Install libusb (for example: sudo apt install libusb-1.0-0)."
    fi
    if ! find_libfuse >/dev/null; then
        warn "libfuse.so.2 not found. Install libfuse2 (for example: sudo apt install libfuse2)."
    fi

    local avail_kb
    avail_kb="$(df -Pk "$ROOT_DIR" | awk 'NR==2 {print $4}')"
    if [[ -n "$avail_kb" && "$avail_kb" -lt $((5 * 1024 * 1024)) ]]; then
        warn "Less than 5 GB free in ${ROOT_DIR}. The two images plus the split image need about 3.5 GB."
    fi

    if ! grep -Rqs 'idVendor}=="0fca"' /etc/udev/rules.d /lib/udev/rules.d /usr/lib/udev/rules.d 2>/dev/null; then
        warn "No udev rule for BlackBerry USB vendor 0fca."
        cat <<'EOF'
Create /etc/udev/rules.d/51-blackberry.rules with:

    SUBSYSTEM=="usb", ATTR{idVendor}=="0fca", MODE="0660", TAG+="uaccess"

Then run:

    sudo udevadm control --reload-rules
    sudo udevadm trigger
EOF
    fi

    log "Host check passed."
}

require_image() {
    local file="$1" label="$2"
    [[ -f "$file" ]] || die "${label} not found: ${file}. Run: ./scripts/root-playbook.sh download"
}

download_all() {
    mkdir -p "$FW_DIR" "$PSYDEN_DIR" "$TOOLS_DIR" "$SSH_DIR" "$BACKUP_DIR"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log "DRY RUN: would download/verify:"
        [[ "${TOOLS_ONLY:-0}" -eq 0 ]] && {
            printf '  %s\n  %s\n' "$OFFICIAL_URL" "$ROOT_EXE_URL"
        }
        local entry
        for entry in "${PSYDEN_FILES[@]}"; do
            printf '  %s/%s\n' "$PSYDEN_BASE_URL" "${entry%%:*}"
        done
        printf '  %s\n' "${PLAYBOOK_BB10MT_ZIP:-$BB10MT_URL}"
        return 0
    fi

    if [[ "${TOOLS_ONLY:-0}" -eq 0 ]]; then
        if [[ -n "${PLAYBOOK_OFFICIAL_IMAGE:-}" ]]; then
            require_image "${PLAYBOOK_OFFICIAL_IMAGE}" "Official image"
            local actual
            actual="$(md5_of "${PLAYBOOK_OFFICIAL_IMAGE}")"
            [[ "$actual" == "$OFFICIAL_MD5" ]] || warn "MD5 mismatch for local official image: expected ${OFFICIAL_MD5}, got ${actual}"
            link_into "${PLAYBOOK_OFFICIAL_IMAGE}" "${FW_DIR}/${OFFICIAL_NAME}"
            log "Using local official image ${PLAYBOOK_OFFICIAL_IMAGE}"
        else
            download_md5 "$OFFICIAL_URL" "${FW_DIR}/${OFFICIAL_NAME}" "$OFFICIAL_MD5"
        fi

        if [[ -n "${PLAYBOOK_ROOT_IMAGE:-}" ]]; then
            require_image "${PLAYBOOK_ROOT_IMAGE}" "Root image"
            local actual
            actual="$(md5_of "${PLAYBOOK_ROOT_IMAGE}")"
            [[ "$actual" == "$ROOT_EXE_MD5" ]] || warn "MD5 mismatch for local root image: expected ${ROOT_EXE_MD5}, got ${actual}"
            link_into "${PLAYBOOK_ROOT_IMAGE}" "${FW_DIR}/${ROOT_EXE_NAME}"
            log "Using local root image ${PLAYBOOK_ROOT_IMAGE}"
        else
            download_md5 "$ROOT_EXE_URL" "${FW_DIR}/${ROOT_EXE_NAME}" "$ROOT_EXE_MD5"
        fi
    fi

    local entry name md5
    for entry in "${PSYDEN_FILES[@]}"; do
        name="${entry%%:*}"
        md5="${entry##*:}"
        download_md5 "${PSYDEN_BASE_URL}/${name}" "${PSYDEN_DIR}/${name}" "$md5"
    done

    local zip="${ROOT_DIR}/v3root.zip"
    if [[ -n "${PLAYBOOK_BB10MT_ZIP:-}" ]]; then
        zip="${PLAYBOOK_BB10MT_ZIP}"
        require_image "$zip" "bb10mt zip"
        local actual
        actual="$(sha256sum "$zip" | awk '{print $1}')"
        [[ "$actual" == "$BB10MT_SHA256" ]] || warn "SHA-256 mismatch for local bb10mt zip: expected ${BB10MT_SHA256}, got ${actual}"
        link_into "$zip" "${ROOT_DIR}/v3root.zip"
    else
        download_sha256 "$BB10MT_URL" "$zip" "$BB10MT_SHA256"
    fi

    log "Extracting bb10mt"
    local f
    for f in bb10mt bb10mt.ini loaders.dat loaders.ini; do
        unzip -o -q "$zip" "$f" -d "$TOOLS_DIR" 2>/dev/null || true
    done
    [[ -x "${TOOLS_DIR}/bb10mt" ]] || chmod +x "${TOOLS_DIR}/bb10mt" 2>/dev/null || true
    [[ -f "${TOOLS_DIR}/bb10mt" ]] || die "bb10mt was not found in ${zip}"
    for f in bb10mt.ini loaders.dat loaders.ini; do
        [[ -f "${TOOLS_DIR}/${f}" ]] || die "${f} was not found in ${zip}"
    done

    mkdir -p "${TOOLS_DIR}/lib"
    local lzo usb
    lzo="$(find_liblzo2)" || die "liblzo2.so.2 not found on this host."
    usb="$(find_libusb)"  || die "libusb-1.0.so.0 not found on this host."
    ln -sf "$lzo" "${TOOLS_DIR}/lib/liblzo2.so"
    ln -sf "$usb" "${TOOLS_DIR}/lib/libusb-1.0.so"

    log "Artifacts ready in ${ROOT_DIR}"
    log "Next: ./scripts/root-playbook.sh flash-official"
}

show_status() {
    local official root_exe zip
    official="$(official_image)"
    root_exe="$(root_image)"
    zip="${PLAYBOOK_BB10MT_ZIP:-${ROOT_DIR}/v3root.zip}"

    status_line() {
        local label="$1" file="$2" expected="${3:-}"
        if [[ -f "$file" ]]; then
            local size md5 extra=""
            size="$(du -Lh "$file" | awk '{print $1}')"
            md5="$(md5_of "$file")"
            if [[ -n "$expected" ]]; then
                if [[ "$md5" == "$expected" ]]; then extra=" (md5 ok)"; else extra=" (md5 MISMATCH)"; fi
            fi
            printf '  %-22s %s  %s%s\n' "$label" "$size" "$file" "$extra"
        else
            printf '  %-22s %s\n' "$label" "missing: $file"
        fi
    }

    log "Artifacts"
    status_line "official image" "$official" "$OFFICIAL_MD5"
    status_line "root image" "$root_exe" "$ROOT_EXE_MD5"
    status_line "root setup" "${PSYDEN_DIR}/PlayBook-root-setup-V3.py"
    status_line "QCL" "${PSYDEN_DIR}/QCL.py"
    status_line "bb10mt" "${TOOLS_DIR}/bb10mt"
    status_line "bb10mt zip" "$zip"

    local signed
    signed="$(find "$SPLIT_DIR" -maxdepth 1 -type f -name '*.signed' 2>/dev/null | head -n1 || true)"
    [[ -n "$signed" ]] && status_line "split root image" "$signed"

    if [[ -f "$SSH_KEY" ]]; then
        printf '  %-22s %s\n' "ssh key" "$SSH_KEY"
    fi
}

run_bb10mt() {
    local bin
    bin="$(bb10mt_bin)"
    [[ -x "$bin" ]] || die "bb10mt not found or not executable: $bin"
    ( cd "$TOOLS_DIR" && LD_LIBRARY_PATH="${TOOLS_DIR}/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}" "$bin" "$@" )
}

run_info() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log "DRY RUN: cd ${TOOLS_DIR} && bb10mt info"
        return 0
    fi
    listener_routine
    printf '\nReading device info (read-only).\n'
    run_bb10mt info
}

usb_vendor_visible() {
    local f
    if command -v lsusb >/dev/null 2>&1; then
        lsusb 2>/dev/null | grep -qi '0fca:' && return 0
    fi
    for f in /sys/bus/usb/devices/*/idVendor; do
        [[ -f "$f" ]] || continue
        [[ "$(cat "$f" 2>/dev/null)" == "0fca" ]] && return 0
    done
    return 1
}

check_device_ready() {
    check_host

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log "DRY RUN: would verify image checksums, USB vendor 0fca, and 'bb10mt info'"
        return 0
    fi

    local bin image
    bin="$(bb10mt_bin)"
    [[ -x "$bin" ]] || die "bb10mt not found or not executable: ${bin}. Run: ./scripts/root-playbook.sh download"

    if [[ "$SKIP_OFFICIAL" -eq 0 ]]; then
        image="$(official_image)"
        [[ -f "$image" ]] || die "Official image not found: ${image}. Run: ./scripts/root-playbook.sh download"
        [[ "$(md5_of "$image")" == "$OFFICIAL_MD5" ]] || die "Official image checksum mismatch: ${image}. Re-run download."
        log "Official image: checksum OK"
    fi

    image="$(root_image)"
    [[ -f "$image" ]] || die "ROOT V1.4 image not found: ${image}. Run: ./scripts/root-playbook.sh download"
    [[ "$(md5_of "$image")" == "$ROOT_EXE_MD5" ]] || die "ROOT V1.4 image checksum mismatch: ${image}. Re-run download."
    log "ROOT V1.4 image: checksum OK"

    if usb_vendor_visible; then
        log "USB: PlayBook vendor 0fca is visible"
    else
        warn "USB vendor 0fca is not visible yet (lsusb/sysfs). bb10mt info is the final check."
    fi

    cat <<'EOF'

--- Verify the PlayBook connection ---

Before you start, charge the PlayBook with its wall charger until the battery is
full. PC USB power is not enough to charge it while it is on, and a tablet that
dies during a flash can be left unusable.

bb10mt must be started before the tablet is plugged in.

1. Unplug the PlayBook's USB cable.
2. Hold the power button until the tablet is completely off.
3. Keep the tablet unplugged.
4. The check below starts bb10mt info and waits for the device.
5. Plug the USB cable back in while the tablet is still off.

EOF
    printf 'Checking bootrom access (read-only).\n'

    local out rc=0
    set +e
    out="$( cd "$TOOLS_DIR" && LD_LIBRARY_PATH="${TOOLS_DIR}/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}" timeout 120 "$bin" info 2>&1 )"
    rc=$?
    set -e
    printf '%s\n' "$out"

    if [[ "$rc" -ne 0 ]]; then
        if [[ "$rc" -eq 124 ]]; then
            die "Timed out waiting for the PlayBook. Re-check power and the USB cable, then retry check-device."
        fi
        die "bb10mt info failed (exit ${rc}). The tablet is not ready to flash."
    fi
    [[ -n "${out//[[:space:]]/}" ]] || die "bb10mt info returned no data; the tablet is not ready to flash."

    log "Device is accessible in bootrom mode and ready to flash."
    printf '\nRemember: each flash ERASES the tablet. Start the flash command with the tablet powered off and unplugged, then plug it in when prompted.\n'
}

confirm_erase() {
    local what="$1"
    [[ "$ASSUME_YES" -eq 1 ]] && return 0
    cat <<EOF

WARNING: flashing ${what} ERASES the PlayBook's storage.
This cannot be undone.

EOF
    local answer
    read -r -p "Type ERASE to continue: " answer
    [[ "$answer" == "ERASE" ]] || die "Aborted."
}

flash_routine() {
    local what="$1"
    listener_routine
    printf '\n%s.\n' "$what"
}

listener_routine() {
    cat <<'EOF'

--- Connect the PlayBook in bootrom mode ---

Make sure the PlayBook is fully charged from its wall charger first. PC USB
power cannot charge it while it is on, and a flash interrupted by a dead
battery can leave the tablet unusable.

bb10mt must be running before the tablet is plugged in.

1. Unplug the PlayBook's USB cable.
2. Hold the power button until the tablet is completely off.
3. Make sure the tablet is still unplugged.
4. Start the tool (it will wait for the device).
5. Plug the USB cable back in while the tablet is still off.

The next command starts bb10mt and waits. Do steps 1-3 now, then run it,
then plug the tablet in.
EOF
}

flash_image() {
    local image="$1" label="$2"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log "DRY RUN: would ERASE and flash ${label}"
        log "DRY RUN: cd ${TOOLS_DIR} && bb10mt flash -i ${image}"
        return 0
    fi
    require_image "$image" "$label"
    confirm_erase "$label"
    flash_routine "$label"
    local rc=0
    run_bb10mt flash -i "$image" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        warn "bb10mt exited with status ${rc}. If the log shows 'Signature send error', that is expected for the ROOT image; otherwise re-check the connection and device state."
    fi
    log "Flash command finished for ${label}"
}

flash_official() {
    flash_image "$(official_image)" "official 2.1.0.1917"
    cat <<'EOF'

The tablet should boot to the language/setup screen. If it does, continue with:
  ./scripts/root-playbook.sh flash-root
EOF
}

split_root() {
    local image
    image="$(root_image)"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        log "DRY RUN: would split ${image} into ${SPLIT_DIR}"
        printf '%s\n' "${SPLIT_DIR}/PlayBook_2.1.0.1917_ROOT_V1.4.0.signed"
        return 0
    fi

    require_image "$image" "ROOT V1.4 image"

    mkdir -p "$SPLIT_DIR"

    local existing
    existing="$(find "$SPLIT_DIR" -maxdepth 1 -type f -name '*.signed' 2>/dev/null | head -n1 || true)"
    if [[ -n "$existing" && "$existing" -nt "$image" ]]; then
        log "Reusing split image: ${existing}"
        printf '%s\n' "$existing"
        return 0
    fi

    rm -f "${SPLIT_DIR}"/*.signed 2>/dev/null || true

    local marker="${SPLIT_DIR}/.split-start"
    : > "$marker"

    log "Splitting $(basename "$image")"
    local rc=0
    set +e
    (
        cd "$SPLIT_DIR"
        LD_LIBRARY_PATH="${TOOLS_DIR}/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}" \
            "$(bb10mt_bin)" split -i "$image" -o "$SPLIT_DIR"
    ) 2>&1 | tee "${SPLIT_DIR}/split.log" >&2
    rc=${PIPESTATUS[0]}
    set -e

    local signed
    signed="$(find "$SPLIT_DIR" "$FW_DIR" -maxdepth 1 -type f -name '*.signed' -newer "$marker" 2>/dev/null | head -n1 || true)"
    if [[ -z "$signed" ]]; then
        signed="$(find "$SPLIT_DIR" -maxdepth 1 -type f -name '*.signed' 2>/dev/null | head -n1 || true)"
    fi
    [[ -n "$signed" ]] || die "bb10mt split did not produce a .signed image (exit ${rc}). See ${SPLIT_DIR}/split.log"

    if [[ "$signed" != "${SPLIT_DIR}/"* ]]; then
        mv -f "$signed" "$SPLIT_DIR/"
        signed="${SPLIT_DIR}/$(basename "$signed")"
    fi

    log "Split image: ${signed}"
    printf '%s\n' "$signed"
}

flash_root() {
    local signed
    signed="$(split_root | tail -n1)"
    if [[ "$DRY_RUN" -eq 0 ]]; then
        [[ -f "$signed" ]] || die "Split image not found: ${signed}"
    fi
    flash_image "$signed" "Psyden ROOT V1.4"
    cat <<'EOF'

The tablet should boot straight to the home screen (it may take a few minutes).
Then, on the tablet:
  1. Settings > Security > Development Mode: ON (set a device password).
  2. Settings > Storage & Sharing > USB Connections: "Connect to Mac".
When the host sees the USB network link, run:
  ./scripts/root-playbook.sh root --device-password '<password>'
EOF
}

check_device_tcp() {
    local port="$1"
    timeout 3 bash -c "exec 3<>/dev/tcp/${DEVICE_IP}/${port}" 2>/dev/null
}

check_dev_mode() {
    if check_device_tcp 443; then
        return 0
    fi
    warn "Cannot reach https://${DEVICE_IP}/ over the USB network."
    if command -v ip >/dev/null 2>&1; then
        ip -br addr 2>/dev/null | grep -E '169\.254\.' || true
    fi
    cat <<EOF
Check on the tablet:
  - Settings > Security > Development Mode is ON
  - Settings > Storage & Sharing > USB Connections is "Connect to Mac"
  - The USB cable is connected directly (no hub)
If the host shows the tablet as a CD-ROM (0fca:8020), run: eject /dev/sr0
EOF
    [[ "$ASSUME_YES" -eq 1 ]] && die "Device is not reachable."
    local answer
    read -r -p "Continue anyway? [y/N] " answer
    [[ "$answer" =~ ^[Yy]$ ]] || die "Aborted."
}

run_root_setup() {
    local script="${PSYDEN_DIR}/PlayBook-root-setup-V3.py"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log "DRY RUN: python3 ${script} --ip ${DEVICE_IP} --password <device-password>"
        return 0
    fi
    [[ -f "$script" ]] || die "Root setup script not found: ${script}. Run download first."
    check_dev_mode
    log "Running PlayBook root setup at ${DEVICE_IP}"
    if [[ -n "$DEVICE_PASSWORD" ]]; then
        python3 "$script" --ip "$DEVICE_IP" --password "$DEVICE_PASSWORD"
    else
        python3 "$script" --ip "$DEVICE_IP"
    fi
    log "Root setup finished."
    log "Next: ./scripts/root-playbook.sh ssh-key"
}

install_bar() {
    local bar="$BAR_FILE"
    local setup="${PSYDEN_DIR}/PlayBook-root-setup-V3.py"
    [[ -n "$bar" ]] || die "No BAR specified. Pass --bar <file> or set PLAYBOOK_BAR."
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log "DRY RUN: python3 ${REPO_DIR}/scripts/install-bar.py --bar ${bar} --device ${DEVICE_IP} --setup-script ${setup}"
        return 0
    fi
    [[ -f "$bar" ]] || die "BAR not found: ${bar}."
    [[ -f "$setup" ]] || die "Root setup script not found: ${setup}. Run download first."
    local password="$DEVICE_PASSWORD"
    if [[ -z "$password" ]]; then
        read -rsp "PlayBook password: " password
        printf '\n'
    fi
    python3 "${REPO_DIR}/scripts/install-bar.py" \
        --bar "$bar" \
        --device "$DEVICE_IP" \
        --password "$password" \
        --setup-script "$setup"
}

wait_for_qconn() {
    for _ in $(seq 1 30); do
        if check_device_tcp 9090; then
            return 0
        fi
        sleep 1
    done
    return 1
}

generate_ssh_key() {
    mkdir -p "$(dirname "$SSH_KEY")"
    chmod 700 "$(dirname "$SSH_KEY")" 2>/dev/null || true
    if [[ ! -f "$SSH_KEY" ]]; then
        log "Generating 4096-bit RSA key with exponent 3 (fits the PlayBook's key upload limit)"
        if ! openssl genrsa -3 -traditional -out "$SSH_KEY" 4096 >/dev/null 2>&1; then
            openssl genrsa -3 -out "$SSH_KEY" 4096 >/dev/null
        fi
        chmod 600 "$SSH_KEY"
    fi
    if [[ ! -f "${SSH_KEY}.pub" ]]; then
        ssh-keygen -y -f "$SSH_KEY" | tr -d '\n' > "${SSH_KEY}.pub"
    fi
    local bytes
    bytes="$(wc -c < "${SSH_KEY}.pub" | tr -d ' ')"
    if [[ "$bytes" -gt 720 ]]; then
        die "Public key is ${bytes} bytes; the PlayBook upload limit is 720. Remove the key and retry."
    fi
    log "SSH key: ${SSH_KEY} (${bytes}-byte public key)"
}

ssh_opts() {
    printf '%s\n' \
        -o BatchMode=yes \
        -o StrictHostKeyChecking=accept-new \
        -o UserKnownHostsFile="${SSH_DIR}/known_hosts" \
        -o HostKeyAlgorithms=+ssh-rsa \
        -o PubkeyAcceptedAlgorithms=+ssh-rsa \
        -o KexAlgorithms=+diffie-hellman-group14-sha1 \
        -o Ciphers=+aes128-ctr \
        -o MACs=+hmac-sha1 \
        -o ConnectTimeout=5
}

ssh_test() {
    local opts
    mapfile -t opts < <(ssh_opts)
    ssh "${opts[@]}" -i "$SSH_KEY" "root@${DEVICE_IP}" 'echo ok' 2>/dev/null | grep -q '^ok$'
}

write_ssh_config() {
    mkdir -p "$SSH_DIR"
    cat > "${SSH_DIR}/config" <<EOF
Host playbook
    HostName ${DEVICE_IP}
    User root
    IdentityFile ${SSH_KEY}
    UserKnownHostsFile ${SSH_DIR}/known_hosts
    StrictHostKeyChecking accept-new
    HostKeyAlgorithms +ssh-rsa
    PubkeyAcceptedAlgorithms +ssh-rsa
    KexAlgorithms +diffie-hellman-group14-sha1
    Ciphers +aes128-ctr
    MACs +hmac-sha1
EOF
    chmod 600 "${SSH_DIR}/config"
}

install_ssh_key() {
    local qcl="${PSYDEN_DIR}/QCL.py"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log "DRY RUN: generate a 4096-bit RSA key at ${SSH_KEY}"
        log "DRY RUN: python3 ${qcl} --host ${DEVICE_IP} --port 9090 put ${SSH_KEY}.pub /accounts/devuser/.ssh/authorized_keys2"
        log "DRY RUN: test: ssh -i ${SSH_KEY} root@${DEVICE_IP}"
        return 0
    fi
    [[ -f "$qcl" ]] || die "QCL.py not found: ${qcl}. Run download first."
    generate_ssh_key

    log "Waiting for qconn:9090 (the temporary root door)"
    wait_for_qconn || die "qconn:9090 is not reachable. Make sure the root setup succeeded and Development Mode is on."

    mkdir -p "$BACKUP_DIR"
    log "Saving the image's original authorized_keys2"
    python3 "$qcl" --host "$DEVICE_IP" --port 9090 get "/accounts/devuser/.ssh/authorized_keys2" "${BACKUP_DIR}/authorized_keys2.psyden-orig" || \
        warn "Could not back up the original authorized_keys2."

    log "Installing the public key via qconn"
    python3 "$qcl" --host "$DEVICE_IP" --port 9090 put "${SSH_KEY}.pub" "/accounts/devuser/.ssh/authorized_keys2"

    log "Setting authorized_keys2 permissions"
    python3 "$qcl" --host "$DEVICE_IP" --port 9090 --mode 0600 chmod "/accounts/devuser/.ssh/authorized_keys2" || \
        warn "Could not chmod authorized_keys2; sshd has StrictModes disabled, so this is usually harmless."

    write_ssh_config

    log "Testing SSH as root"
    for _ in $(seq 1 10); do
        if ssh_test; then
            log "SSH works. Use: ssh -F ${SSH_DIR}/config playbook"
            print_hardening_advice
            return 0
        fi
        sleep 1
    done

    warn "SSH key login failed. qconn:9090 is still available."
    cat <<EOF
Try manually:
  ssh -F ${SSH_DIR}/config playbook
If the key was truncated, remove ${SSH_KEY} and ${SSH_KEY}.pub, then re-run:
  ./scripts/root-playbook.sh ssh-key
EOF
    return 1
}

print_hardening_advice() {
    cat <<'EOF'

WARNING: the ROOT V1.4 image opens an unauthenticated root shell on port 9090
and allows password/empty-password root SSH. Run the hardening step now:

  ./scripts/root-playbook.sh harden
EOF
}

fetch_remote() {
    local remote="$1" local="$2"
    local opts
    mapfile -t opts < <(ssh_opts)
    scp -O "${opts[@]}" -i "$SSH_KEY" "root@${DEVICE_IP}:${remote}" "$local"
}

push_remote() {
    local local_file="$1" remote="$2"
    local opts
    mapfile -t opts < <(ssh_opts)
    scp -O "${opts[@]}" -i "$SSH_KEY" "$local_file" "root@${DEVICE_IP}:${remote}"
}

remote_sh() {
    local opts
    mapfile -t opts < <(ssh_opts)
    ssh "${opts[@]}" -i "$SSH_KEY" "root@${DEVICE_IP}" "$@"
}

set_sshd_option() {
    local file="$1" key="$2" value="$3"
    if grep -q "^[[:space:]]*${key}[[:space:]]" "$file"; then
        sed -i "s|^[[:space:]]*${key}[[:space:]].*|${key} ${value}|" "$file"
    else
        printf '%s %s\n' "$key" "$value" >> "$file"
    fi
}

harden_root_kit() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log "DRY RUN: back up and harden /accounts/devuser/root.sh, sshd_config, sshd-watchdog.sh, opt/www/cgi/RLogging.cgi"
        log "DRY RUN: then stop qconn:9090 and fix permissions"
        return 0
    fi
    [[ -f "$SSH_KEY" ]] || die "SSH key not found: ${SSH_KEY}. Run ssh-key first."
    ssh_test || die "SSH key login does not work yet. Run ssh-key first."

    mkdir -p "$BACKUP_DIR"
    local files=(
        "/accounts/devuser/root.sh"
        "/accounts/devuser/sshd_config"
        "/accounts/devuser/sshd-watchdog.sh"
        "/accounts/devuser/opt/www/cgi/RLogging.cgi"
    )
    local remote name
    for remote in "${files[@]}"; do
        name="$(basename "$remote")"
        log "Backing up ${remote}"
        fetch_remote "$remote" "${BACKUP_DIR}/${name}"
    done

    log "Applying local hardening edits"
    grep -v 'qconn' "${BACKUP_DIR}/root.sh" > "${BACKUP_DIR}/root.sh.new" || true
    grep -v 'qconn' "${BACKUP_DIR}/RLogging.cgi" > "${BACKUP_DIR}/RLogging.cgi.new" || true
    [[ -s "${BACKUP_DIR}/root.sh.new" ]] || die "Hardening produced an empty root.sh; refusing to upload it."
    [[ -s "${BACKUP_DIR}/RLogging.cgi.new" ]] || die "Hardening produced an empty RLogging.cgi; refusing to upload it."

    cp -f "${BACKUP_DIR}/sshd_config" "${BACKUP_DIR}/sshd_config.new"
    set_sshd_option "${BACKUP_DIR}/sshd_config.new" "PermitRootLogin" "without-password"
    set_sshd_option "${BACKUP_DIR}/sshd_config.new" "PermitEmptyPasswords" "no"
    set_sshd_option "${BACKUP_DIR}/sshd_config.new" "PasswordAuthentication" "no"

    sed -e 's/^\([[:space:]]*\)sleep 1[[:space:]]*$/\1sleep 10/' \
        "${BACKUP_DIR}/sshd-watchdog.sh" > "${BACKUP_DIR}/sshd-watchdog.sh.new"

    log "Uploading hardened files"
    push_remote "${BACKUP_DIR}/root.sh.new" "/accounts/devuser/root.sh.new"
    push_remote "${BACKUP_DIR}/RLogging.cgi.new" "/accounts/devuser/opt/www/cgi/RLogging.cgi.new"
    push_remote "${BACKUP_DIR}/sshd_config.new" "/accounts/devuser/sshd_config.new"
    push_remote "${BACKUP_DIR}/sshd-watchdog.sh.new" "/accounts/devuser/sshd-watchdog.sh.new"

    log "Installing hardened files and fixing permissions"
    remote_sh '
        set -e
        cd /accounts/devuser
        [ -f root.sh.psyden-orig ] || cp root.sh root.sh.psyden-orig
        [ -f opt/www/cgi/RLogging.cgi.psyden-orig ] || cp opt/www/cgi/RLogging.cgi opt/www/cgi/RLogging.cgi.psyden-orig
        [ -f sshd_config.psyden-orig ] || cp sshd_config sshd_config.psyden-orig
        [ -f sshd-watchdog.sh.psyden-orig ] || cp sshd-watchdog.sh sshd-watchdog.sh.psyden-orig
        [ -f /var/etc/ssh/sshd_config.psyden-orig ] || cp /var/etc/ssh/sshd_config /var/etc/ssh/sshd_config.psyden-orig
        mv -f root.sh.new root.sh
        mv -f opt/www/cgi/RLogging.cgi.new opt/www/cgi/RLogging.cgi
        mv -f sshd_config.new sshd_config
        mv -f sshd-watchdog.sh.new sshd-watchdog.sh
        chmod 755 root.sh opt/www/cgi/RLogging.cgi sshd-watchdog.sh
        chmod 644 sshd_config
        cp -f sshd_config /var/etc/ssh/sshd_config
        chmod 644 /var/etc/ssh/sshd_config
        chmod -R go-w bin lib symlink opt/www opt/webkit 2>/dev/null || true
        chmod 777 opt/www/log 2>/dev/null || true
        chmod go-w root.sh sshd-watchdog.sh sshd_config restart-launcher.sh symlink.sh sloginfo.sh opt/www/cgi/RLogging.cgi 2>/dev/null || true
    '

    log "Stopping the unauthenticated qconn:9090 door"
    cat > "${BACKUP_DIR}/stop-qconn.sh" <<'EOF'
for p in $(pidin arg | awk '/qconn port=9090/ {print $1}'); do
    kill "$p" 2>/dev/null || true
done
EOF
    push_remote "${BACKUP_DIR}/stop-qconn.sh" "/tmp/pb-stop-qconn.sh"
    remote_sh 'sh /tmp/pb-stop-qconn.sh; rm -f /tmp/pb-stop-qconn.sh' || true

    if check_device_tcp 9090; then
        warn "Port 9090 is still open. Stop qconn manually from an SSH session:"
        warn "  pidin arg | awk '/qconn port=9090/ {print \$1}'   # then kill the PID"
    else
        log "qconn:9090 is closed."
    fi

    log "Hardening staged."
    cat <<EOF

The hardened root.sh/RLogging.cgi take effect on the next root run (after a
reboot, or after re-running the root setup). They remove the qconn door and
enforce key-only SSH.

Backups are in: ${BACKUP_DIR}
SSH: ssh -F ${SSH_DIR}/config playbook
EOF
}

require_root_ssh() {
    [[ -f "$SSH_KEY" ]] || die "SSH key not found: ${SSH_KEY}. Run ssh-key first."
    ssh_test || die "SSH key login does not work yet. Run ssh-key first."
}

write_display_pps() {
    local cmd="" line
    for line in "$@"; do
        cmd+="echo '${line}' >> ${PPS_DISPLAY}; "
    done
    remote_sh "$cmd"
}

show_display_pps() {
    local content
    if ! content="$(remote_sh "cat ${PPS_DISPLAY}")"; then
        warn "Could not read ${PPS_DISPLAY}."
        return 1
    fi
    printf '%s\n' "$content" >&2
}

verify_keep_awake() {
    local content key failed=0
    content="$(remote_sh "cat ${PPS_DISPLAY}")" || return 1
    for key in backlightTimeout sleepTimeout backlightTimeoutCharging sleepTimeoutCharging; do
        if ! printf '%s\n' "$content" | grep -Eq "^${key}:n:${KEEP_AWAKE_TIMEOUT}$"; then
            warn "${key} did not read back as ${KEEP_AWAKE_TIMEOUT}."
            failed=1
        fi
    done
    for key in backlightAutoDim backlightAutoDimCharging; do
        if ! printf '%s\n' "$content" | grep -Eq "^${key}:b:false$"; then
            warn "${key} did not read back as false."
            failed=1
        fi
    done
    return "$failed"
}

keep_awake() {
    local values=(
        "backlightAutoDim:b:false"
        "backlightAutoDimCharging:b:false"
        "backlightTimeout:n:${KEEP_AWAKE_TIMEOUT}"
        "backlightTimeoutCharging:n:${KEEP_AWAKE_TIMEOUT}"
        "sleepTimeout:n:${KEEP_AWAKE_TIMEOUT}"
        "sleepTimeoutCharging:n:${KEEP_AWAKE_TIMEOUT}"
    )
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log "DRY RUN: write keep-awake values to ${PPS_DISPLAY} on ${DEVICE_IP}:"
        printf '  %s\n' "${values[@]}" >&2
        return 0
    fi
    require_root_ssh
    log "Disabling display dimming and standby timeouts via ${PPS_DISPLAY}"
    write_display_pps "${values[@]}"
    show_display_pps || true
    if verify_keep_awake; then
        log "Keep-awake applied; the display should stay lit while the clock app is visible."
    else
        warn "Some values did not read back as expected. power_brain may have rejected them."
    fi
}

restore_display() {
    local values=(
        "backlightAutoDim:b:true"
        "backlightAutoDimCharging:b:true"
        "backlightTimeout:n:90"
        "backlightTimeoutCharging:n:300"
        "sleepTimeout:n:120"
        "sleepTimeoutCharging:n:300"
        "sleepGracePeriod:n:5"
    )
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log "DRY RUN: restore default display values on ${PPS_DISPLAY} on ${DEVICE_IP}:"
        printf '  %s\n' "${values[@]}" >&2
        return 0
    fi
    require_root_ssh
    log "Restoring PlayBook default display timeouts via ${PPS_DISPLAY}"
    write_display_pps "${values[@]}"
    show_display_pps || true
    log "Display defaults restored."
}

guided_all() {
    cat <<'EOF'

Before starting: charge the PlayBook with its wall charger until the battery is
full. PC USB power is not enough to charge it while it is on, and a tablet that
dies during a flash can be left unusable. Do not continue with a low battery.

EOF
    check_host
    download_all

    if [[ "$SKIP_OFFICIAL" -eq 0 ]]; then
        check_device_ready
        flash_official
        cat <<'EOF'

Wait for the tablet to boot to the language/setup screen, then press Enter to
continue with the root image.
EOF
        [[ "$ASSUME_YES" -eq 1 || "$DRY_RUN" -eq 1 ]] || read -r -p "Press Enter when the official boot is complete... " _
    fi

    check_device_ready
    flash_root

    cat <<'EOF'

Now, on the tablet:
  1. Complete the setup screens (or skip them).
  2. Settings > Security > Development Mode: ON (set a device password).
  3. Settings > Storage & Sharing > USB Connections: "Connect to Mac".
  4. Connect the USB cable. If the host sees a CD-ROM, run: eject /dev/sr0
EOF
    [[ "$ASSUME_YES" -eq 1 || "$DRY_RUN" -eq 1 ]] || read -r -p "Press Enter when Development Mode is on and the USB link is up... " _

    run_root_setup
    if ! install_ssh_key; then
        warn "Root setup ran, but SSH key login failed; hardening was skipped."
        return 1
    fi

    local do_harden=1
    if [[ "$ASSUME_YES" -eq 0 && "$DRY_RUN" -eq 0 ]]; then
        local answer
        read -r -p "Harden the root image now (disable qconn:9090, key-only SSH)? [Y/n] " answer
        [[ "$answer" =~ ^[Nn]$ ]] && do_harden=0
    fi
    if [[ "$do_harden" -eq 1 ]]; then
        harden_root_kit
    else
        warn "Not hardened. The unauthenticated qconn:9090 root shell is still open."
    fi

    cat <<'EOF'

Root is complete but tethered. After every reboot:
  1. Turn Development Mode back on.
  2. ./scripts/root-playbook.sh root --device-password '<password>'
  3. ./scripts/root-playbook.sh ssh-key
  4. ./scripts/root-playbook.sh keep-awake   # keep the clock screen lit

To undo keep-awake, run: ./scripts/root-playbook.sh restore-display
EOF
}

main() {
    local command="${1:-}"
    [[ -n "$command" ]] || { usage; exit 1; }
    shift
    parse_args "$@"
    configure_dirs

    case "$command" in
        check)          check_host ;;
        check-device)   check_device_ready ;;
        device-check)   check_device_ready ;;
        download)       check_host; download_all ;;
        status)         show_status ;;
        info)           check_host; run_info ;;
        split)          check_host; split_root ;;
        flash-official) check_host; flash_official ;;
        flash-root)     check_host; flash_root ;;
        root)           check_host 0; run_root_setup ;;
        ssh-key)        check_host 0; install_ssh_key ;;
        harden)         check_host 0; harden_root_kit ;;
        install)        check_host 0; install_bar ;;
        keep-awake)     check_host 0; keep_awake ;;
        restore-display) check_host 0; restore_display ;;
        all)            guided_all ;;
        -h|--help|help) usage ;;
        *)              die "Unknown command: ${command} (use --help)" ;;
    esac
}

main "$@"
