#!/usr/bin/env bash
# ============================================================================
# build-ramdisk.sh — Construct mfsBSD-style ramdisk image
# ============================================================================
# Creates a compressed UFS memory disk image containing the APE userland.
# This ramdisk is loaded by the FreeBSD bootloader into memory and mounted
# as the root filesystem.
#
# Environment variables (set by Makefile):
#   RAMDISK_SIZE_MB — Ramdisk image size in MB
#   RAMDISK_FILE    — Output path for compressed ramdisk
#   USERLAND_DIR    — Userland root to include
#   STAGING_DIR     — Temporary staging area
#   KERNEL_DIR      — Kernel directory (for modules)
#   OVERLAY_DIR     — Extra overlay files
#   GZIP            — gzip binary
#   DD              — dd binary
#   VERBOSE         — Verbosity (0=quiet, 1=verbose)
# ============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
RAMDISK_SIZE_MB="${RAMDISK_SIZE_MB:-256}"
RAMDISK_FILE="${RAMDISK_FILE:-build/ramdisk/mfsroot.gz}"
USERLAND_DIR="${USERLAND_DIR:-build/userland}"
STAGING_DIR="${STAGING_DIR:-build/staging}"
KERNEL_DIR="${KERNEL_DIR:-build/kernel}"
OVERLAY_DIR="${OVERLAY_DIR:-overlay}"
GZIP="${GZIP:-gzip}"
DD="${DD:-dd}"
VERBOSE="${VERBOSE:-0}"

# Derived paths
RAMDISK_RAW="${RAMDISK_FILE%.gz}"
RAMDISK_MNT="${STAGING_DIR}/ramdisk-mnt"

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
log()  { echo "[ramdisk] $*"; }
vlog() { [[ "$VERBOSE" == "1" ]] && echo "[ramdisk]   $*" || true; }
die()  { echo "[ramdisk] ERROR: $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Cleanup handler
# ---------------------------------------------------------------------------
cleanup() {
    # Unmount if mounted
    if mountpoint -q "$RAMDISK_MNT" 2>/dev/null; then
        umount "$RAMDISK_MNT" 2>/dev/null || true
    fi

    # Detach md device if set
    if [[ -n "${MD_UNIT:-}" ]]; then
        mdconfig -d -u "${MD_UNIT#md}" 2>/dev/null || true
    fi

    # Detach loop device if set
    if [[ -n "${LOOP_DEV:-}" ]]; then
        losetup -d "$LOOP_DEV" 2>/dev/null || true
    fi
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# Create ramdisk on FreeBSD (native method)
# ---------------------------------------------------------------------------
create_ramdisk_freebsd() {
    log "Creating ramdisk using FreeBSD mdconfig..."

    # Create raw image
    mkdir -p "$(dirname "$RAMDISK_RAW")"
    $DD if=/dev/zero of="$RAMDISK_RAW" bs=1M count="$RAMDISK_SIZE_MB" status=none

    # Attach as memory disk
    MD_UNIT=$(mdconfig -a -t vnode -f "$RAMDISK_RAW")
    log "  Attached as /dev/${MD_UNIT}"

    # Create UFS filesystem
    newfs -O 2 -o space "/dev/${MD_UNIT}"
    log "  Created UFS filesystem"

    # Mount
    mkdir -p "$RAMDISK_MNT"
    mount "/dev/${MD_UNIT}" "$RAMDISK_MNT"
    log "  Mounted at $RAMDISK_MNT"

    # Copy userland
    populate_ramdisk "$RAMDISK_MNT"

    # Unmount and detach
    umount "$RAMDISK_MNT"
    mdconfig -d -u "${MD_UNIT#md}"
    unset MD_UNIT

    log "  FreeBSD ramdisk created."
}

# ---------------------------------------------------------------------------
# Create ramdisk on Linux (using makefs or loopback)
# ---------------------------------------------------------------------------
create_ramdisk_linux() {
    if command -v makefs >/dev/null 2>&1; then
        create_ramdisk_makefs
    elif [[ "$(id -u)" == "0" ]]; then
        create_ramdisk_loopback
    else
        create_ramdisk_tar_fallback
    fi
}

create_ramdisk_makefs() {
    log "Creating ramdisk using makefs..."

    # makefs can create UFS images without root or special devices
    # Some Linux distros have makefs (from FreeBSD, ported)
    local ramdisk_staging="${STAGING_DIR}/ramdisk-root"
    rm -rf "$ramdisk_staging"
    mkdir -p "$ramdisk_staging"

    populate_ramdisk "$ramdisk_staging"

    mkdir -p "$(dirname "$RAMDISK_RAW")"
    makefs -t ffs -s "${RAMDISK_SIZE_MB}M" "$RAMDISK_RAW" "$ramdisk_staging"

    log "  makefs ramdisk created."
}

create_ramdisk_loopback() {
    log "Creating ramdisk using Linux loopback..."

    mkdir -p "$(dirname "$RAMDISK_RAW")"
    $DD if=/dev/zero of="$RAMDISK_RAW" bs=1M count="$RAMDISK_SIZE_MB" status=none

    # Note: Linux doesn't natively support UFS creation.
    # Options:
    #   1. Use ext2/ext3 (FreeBSD can mount these)
    #   2. Cross-compile FreeBSD's newfs
    #   3. Use makefs (if available)
    #
    # We'll use ext2 as a compatible fallback — FreeBSD has ext2fs support.

    if command -v mkfs.ext2 >/dev/null 2>&1; then
        mkfs.ext2 -q -F "$RAMDISK_RAW"
        LOOP_DEV=$(losetup -f --show "$RAMDISK_RAW")
        mkdir -p "$RAMDISK_MNT"
        mount "$LOOP_DEV" "$RAMDISK_MNT"

        populate_ramdisk "$RAMDISK_MNT"

        umount "$RAMDISK_MNT"
        losetup -d "$LOOP_DEV"
        unset LOOP_DEV

        log "  Linux loopback ramdisk created (ext2 — FreeBSD compatible)."
        log "  NOTE: For best results, use UFS via makefs or build on FreeBSD."
    else
        die "No filesystem creation tools available"
    fi
}

create_ramdisk_tar_fallback() {
    log "Creating ramdisk as tar archive (no root access)..."
    log "  WARNING: This is a fallback — not a bootable filesystem image."
    log "  Build on FreeBSD or as root on Linux for a proper ramdisk."

    local ramdisk_staging="${STAGING_DIR}/ramdisk-root"
    rm -rf "$ramdisk_staging"
    mkdir -p "$ramdisk_staging"

    populate_ramdisk "$ramdisk_staging"

    # Create a tar archive instead
    mkdir -p "$(dirname "$RAMDISK_RAW")"

    # Use genext2fs if available (doesn't require root)
    if command -v genext2fs >/dev/null 2>&1; then
        log "  Using genext2fs (no root required)..."
        genext2fs -b $((RAMDISK_SIZE_MB * 1024)) -d "$ramdisk_staging" "$RAMDISK_RAW"
    elif command -v mksquashfs >/dev/null 2>&1; then
        log "  Using mksquashfs as fallback..."
        mksquashfs "$ramdisk_staging" "$RAMDISK_RAW" -noappend -quiet 2>/dev/null
    else
        # Last resort: create a cpio archive (FreeBSD initrd-style)
        log "  Using cpio archive as last resort..."
        (cd "$ramdisk_staging" && find . | cpio -o -H newc --quiet) > "$RAMDISK_RAW"
    fi
}

# ---------------------------------------------------------------------------
# Populate ramdisk with userland and system files
# ---------------------------------------------------------------------------
populate_ramdisk() {
    local root="$1"

    log "  Populating ramdisk filesystem..."

    # Create essential directories
    mkdir -p "$root"/{bin,sbin,dev,etc,lib,proc,root,tmp,usr/{bin,sbin,lib,local/bin,share},var/{log,run,tmp},mnt,sys}
    chmod 1777 "$root/tmp"
    chmod 700  "$root/root"

    # Copy userland files
    if [[ -d "$USERLAND_DIR" ]]; then
        vlog "Copying userland..."
        cp -a "$USERLAND_DIR"/. "$root"/
    fi

    # Create essential device nodes (requires root, skip if not available)
    if [[ "$(id -u)" == "0" ]]; then
        vlog "Creating device nodes..."
        mknod "$root/dev/null"    c 2 2 2>/dev/null || true
        mknod "$root/dev/zero"    c 2 12 2>/dev/null || true
        mknod "$root/dev/random"  c 2 3 2>/dev/null || true
        mknod "$root/dev/urandom" c 2 4 2>/dev/null || true
        mknod "$root/dev/console" c 0 0 2>/dev/null || true
        mknod "$root/dev/ttyv0"   c 0 0 2>/dev/null || true
    else
        vlog "Skipping device nodes (not root) — devfs will handle this at boot"
    fi

    # Create /etc/fstab for mfsBSD
    cat > "$root/etc/fstab" << 'EOF'
# cosmo-bsd fstab — memory filesystem, nothing to mount persistently
# Device    Mountpoint  FStype  Options     Dump    Pass
devfs       /dev        devfs   rw          0       0
procfs      /proc       procfs  rw          0       0
tmpfs       /tmp        tmpfs   rw,mode=1777 0      0
EOF

    # Create /etc/rc.conf
    cat > "$root/etc/rc.conf" << 'EOF'
# cosmo-bsd rc.conf
hostname="cosmo-bsd"
sendmail_enable="NONE"
sshd_enable="NO"
# Network — DHCP on first interface
ifconfig_DEFAULT="DHCP"
# Minimal services
cleanvar_enable="NO"
dumpdev="NO"
EOF

    # Create /etc/ttys
    cat > "$root/etc/ttys" << 'EOF'
# cosmo-bsd ttys
console none                    unknown off  secure
ttyv0   "/bin/sh"              xterm   on   secure
ttyu0   "/bin/sh"              vt100   on   secure
EOF

    # Ensure init script is present
    if [[ ! -f "$root/etc/rc" ]]; then
        cat > "$root/etc/rc" << 'INITRC'
#!/bin/sh
echo "cosmo-bsd booting..."
export PATH="/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/bin"
mount -t devfs devfs /dev 2>/dev/null || true
mount -t tmpfs tmpfs /tmp 2>/dev/null || true
hostname cosmo-bsd
exec /bin/sh
INITRC
        chmod +x "$root/etc/rc"
    fi

    # Summary
    local file_count
    file_count=$(find "$root" -type f | wc -l)
    local total_size
    total_size=$(du -sh "$root" | cut -f1)
    log "  Ramdisk: ${file_count} files, ${total_size} total"
}

# ---------------------------------------------------------------------------
# Compress ramdisk
# ---------------------------------------------------------------------------
compress_ramdisk() {
    log "Compressing ramdisk..."

    if [[ ! -f "$RAMDISK_RAW" ]]; then
        die "Raw ramdisk not found at $RAMDISK_RAW"
    fi

    local raw_size
    raw_size=$(du -h "$RAMDISK_RAW" | cut -f1)

    $GZIP -9 -f -k "$RAMDISK_RAW" 2>/dev/null || \
        $GZIP -9 -f "$RAMDISK_RAW"

    # Ensure the .gz file is where we expect it
    if [[ ! -f "$RAMDISK_FILE" ]] && [[ -f "${RAMDISK_RAW}.gz" ]]; then
        mv "${RAMDISK_RAW}.gz" "$RAMDISK_FILE"
    fi

    local gz_size
    gz_size=$(du -h "$RAMDISK_FILE" | cut -f1)
    log "  Compressed: ${raw_size} -> ${gz_size}"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    log "Building mfsBSD-style ramdisk..."
    log "  Size: ${RAMDISK_SIZE_MB}MB"
    log "  Output: ${RAMDISK_FILE}"

    # Detect platform and use appropriate method
    if [[ "$(uname -s)" == "FreeBSD" ]]; then
        create_ramdisk_freebsd
    else
        create_ramdisk_linux
    fi

    compress_ramdisk

    log "Ramdisk build complete."
}

main "$@"
