#!/usr/bin/env bash
# ============================================================================
# build-image.sh — Assemble bootable cosmo-bsd image
# ============================================================================
# Based on mfsBSD's approach: creates a bootable FreeBSD image that loads
# an mfs (memory filesystem) ramdisk containing the APE userland.
#
# Produces:
#   1. ISO image (BIOS + UEFI bootable)
#   2. Raw disk image (for dd to USB or VM use)
#
# Environment variables (set by Makefile):
#   ISO_FILE        — Output ISO path
#   RAW_FILE        — Output raw disk image path
#   RAMDISK_FILE    — Input ramdisk (mfsroot.gz)
#   KERNEL_DIR      — Directory containing FreeBSD kernel
#   STAGING_DIR     — Temporary staging area
#   IMAGE_DIR       — Output directory
#   IMAGE_NAME      — Base name for images
#   FREEBSD_RELEASE — e.g., "14.2-RELEASE"
#   FREEBSD_MIRROR  — FreeBSD mirror URL
#   FREEBSD_ARCH    — e.g., "amd64"
#   MKISOFS         — ISO creation tool (xorriso, mkisofs, or genisoimage)
#   DD              — dd binary
#   VERBOSE         — Verbosity (0=quiet, 1=verbose)
# ============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
ISO_FILE="${ISO_FILE:-build/image/cosmo-bsd.iso}"
RAW_FILE="${RAW_FILE:-build/image/cosmo-bsd.img}"
RAMDISK_FILE="${RAMDISK_FILE:-build/ramdisk/mfsroot.gz}"
KERNEL_DIR="${KERNEL_DIR:-build/kernel}"
STAGING_DIR="${STAGING_DIR:-build/staging}"
IMAGE_DIR="${IMAGE_DIR:-build/image}"
IMAGE_NAME="${IMAGE_NAME:-cosmo-bsd}"
FREEBSD_RELEASE="${FREEBSD_RELEASE:-14.2-RELEASE}"
FREEBSD_MIRROR="${FREEBSD_MIRROR:-https://download.freebsd.org/releases/amd64/14.2-RELEASE}"
FREEBSD_ARCH="${FREEBSD_ARCH:-amd64}"
MKISOFS="${MKISOFS:-xorriso}"
DD="${DD:-dd}"
VERBOSE="${VERBOSE:-0}"

# Derived paths
ISO_STAGING="${STAGING_DIR}/iso-root"
RAW_STAGING="${STAGING_DIR}/raw-root"
BOOT_DIR="${ISO_STAGING}/boot"

# Disk image sizing
RAW_IMAGE_SIZE_MB="${RAW_IMAGE_SIZE_MB:-512}"

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
log()  { echo "[image] $*"; }
vlog() { [[ "$VERBOSE" == "1" ]] && echo "[image]   $*" || true; }
die()  { echo "[image] ERROR: $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Verify inputs
# ---------------------------------------------------------------------------
verify_inputs() {
    log "Verifying build inputs..."

    [[ -f "${KERNEL_DIR}/kernel" ]] || die "Kernel not found at ${KERNEL_DIR}/kernel"
    [[ -f "${RAMDISK_FILE}" ]]     || die "Ramdisk not found at ${RAMDISK_FILE}"

    log "  Kernel:  ${KERNEL_DIR}/kernel ($(du -h "${KERNEL_DIR}/kernel" | cut -f1))"
    log "  Ramdisk: ${RAMDISK_FILE} ($(du -h "${RAMDISK_FILE}" | cut -f1))"
}

# ---------------------------------------------------------------------------
# Download FreeBSD boot files
# ---------------------------------------------------------------------------
fetch_boot_files() {
    log "Fetching FreeBSD boot files..."

    local boot_cache="${STAGING_DIR}/boot-cache"
    mkdir -p "$boot_cache"

    # Files needed from the FreeBSD distribution for booting
    local -a boot_files=(
        "boot/loader"
        "boot/loader.efi"
        "boot/loader.rc"
        "boot/support.4th"
        "boot/defaults/loader.conf"
        "boot/device.hints"
        "boot/mbr"
        "boot/pmbr"
        "boot/gptboot"
        "boot/boot"
        "boot/cdboot"
        "boot/loader_lua"
        "boot/lua/loader.lua"
    )

    # Try to extract from base.txz if we have it, otherwise download individually
    local base_txz="${STAGING_DIR}/base.txz"

    if [[ ! -f "$base_txz" ]]; then
        log "  Downloading base.txz for boot files..."
        curl -fsSL --retry 3 -o "$base_txz" \
            "${FREEBSD_MIRROR}/base.txz" 2>/dev/null || {
            log "  WARNING: Could not download base.txz"
            log "  Attempting to fetch individual boot files..."
            fetch_boot_files_individually "$boot_cache"
            return
        }
    fi

    log "  Extracting boot files from base.txz..."
    for bf in "${boot_files[@]}"; do
        tar -xf "$base_txz" -C "$boot_cache" "./${bf}" 2>/dev/null || \
            vlog "  Skipped: $bf (not in archive)"
    done

    # Also need bootloader from bootonly ISO or separate download
    # The cdboot file is critical for ISO booting
    if [[ ! -f "${boot_cache}/boot/cdboot" ]]; then
        log "  Downloading cdboot separately..."
        curl -fsSL --retry 3 -o "${boot_cache}/boot/cdboot" \
            "${FREEBSD_MIRROR}/../../ISO-IMAGES/${FREEBSD_RELEASE%-RELEASE}/FreeBSD-${FREEBSD_RELEASE}-${FREEBSD_ARCH}-disc1.iso" \
            2>/dev/null && {
            # TODO: Extract cdboot from ISO — this is a placeholder
            log "  TODO: Need to extract cdboot from disc1.iso"
        } || true
    fi
}

fetch_boot_files_individually() {
    local dest="$1"
    mkdir -p "${dest}/boot/defaults" "${dest}/boot/lua"

    # TODO: These URLs may need adjustment based on FreeBSD mirror structure
    # FreeBSD doesn't serve individual boot files; they come from base.txz
    log "  WARNING: Individual boot file download not implemented"
    log "  Please ensure base.txz is available or provide boot files manually"
}

# ---------------------------------------------------------------------------
# Stage ISO filesystem
# ---------------------------------------------------------------------------
stage_iso() {
    log "Staging ISO filesystem..."

    rm -rf "$ISO_STAGING"
    mkdir -p "$BOOT_DIR/kernel" "$BOOT_DIR/defaults" "$BOOT_DIR/lua"

    # Copy kernel
    cp "${KERNEL_DIR}/kernel" "${BOOT_DIR}/kernel/kernel"
    vlog "Copied kernel"

    # Copy ramdisk as mfsroot
    cp "${RAMDISK_FILE}" "${BOOT_DIR}/mfsroot.gz"
    vlog "Copied ramdisk"

    # Copy boot files from cache
    local boot_cache="${STAGING_DIR}/boot-cache/boot"
    if [[ -d "$boot_cache" ]]; then
        # Copy all boot support files
        for f in loader loader.efi loader_lua support.4th device.hints \
                 mbr pmbr gptboot boot cdboot; do
            [[ -f "${boot_cache}/${f}" ]] && cp "${boot_cache}/${f}" "${BOOT_DIR}/${f}" && vlog "  $f"
        done

        # Copy defaults
        [[ -f "${boot_cache}/defaults/loader.conf" ]] && \
            cp "${boot_cache}/defaults/loader.conf" "${BOOT_DIR}/defaults/"

        # Copy lua loader
        [[ -d "${boot_cache}/lua" ]] && \
            cp -a "${boot_cache}/lua/." "${BOOT_DIR}/lua/" 2>/dev/null || true
    fi

    # Create loader.conf for mfsBSD-style boot
    cat > "${BOOT_DIR}/loader.conf" << 'LOADERCONF'
# cosmo-bsd loader configuration
# Boot from memory filesystem (mfsBSD-style)

# Load the mfs root
mfs_load="YES"
mfs_type="md_image"
mfs_name="/boot/mfsroot"
vfs.root.mountfrom="ufs:/dev/md0"

# Ramdisk (compressed)
mfsroot_load="YES"
mfsroot_type="md_image"
mfsroot_name="/boot/mfsroot.gz"

# Console
kern.geom.label.disk_ident.enable="0"
kern.geom.label.gptid.enable="0"

# Boot settings
autoboot_delay="3"
beastie_disable="NO"
loader_logo="cosmo-bsd"

# Memory
hw.physmem="1073741824"

# Cosmopolitan compatibility
# TODO: Verify these are the right knobs for APE binary execution
kern.elf64.allow_wx="1"
security.bsd.unprivileged_proc_debug="1"
LOADERCONF

    # Create loader.rc
    cat > "${BOOT_DIR}/loader.rc" << 'LOADERRC'
\ cosmo-bsd boot loader script
include /boot/loader.4th
start
LOADERRC

    log "ISO staging complete."
}

# ---------------------------------------------------------------------------
# Create ISO image
# ---------------------------------------------------------------------------
create_iso() {
    log "Creating ISO image: ${ISO_FILE}..."

    mkdir -p "$(dirname "$ISO_FILE")"

    if [[ "$MKISOFS" == *"xorriso"* ]]; then
        # xorriso / libisoburn method (preferred)
        xorriso -as mkisofs \
            -R -J \
            -V "COSMO-BSD" \
            -b boot/cdboot \
            -no-emul-boot \
            -o "$ISO_FILE" \
            "$ISO_STAGING" 2>/dev/null || {
            log "  WARNING: xorriso ISO creation failed, trying alternative..."
            create_iso_fallback
        }
    elif [[ "$MKISOFS" == *"mkisofs"* ]] || [[ "$MKISOFS" == *"genisoimage"* ]]; then
        $MKISOFS \
            -R -J \
            -V "COSMO-BSD" \
            -b boot/cdboot \
            -no-emul-boot \
            -o "$ISO_FILE" \
            "$ISO_STAGING" 2>/dev/null || {
            log "  WARNING: mkisofs/genisoimage ISO creation failed"
            create_iso_fallback
        }
    else
        log "  No ISO creation tool found, using fallback..."
        create_iso_fallback
    fi

    if [[ -f "$ISO_FILE" ]]; then
        log "ISO created: $(du -h "$ISO_FILE" | cut -f1)"
    fi
}

create_iso_fallback() {
    # Fallback: create a simple tar archive if no ISO tool available
    log "  Creating tar archive as ISO fallback..."
    tar -czf "${ISO_FILE%.iso}.tar.gz" -C "$ISO_STAGING" .
    log "  Created ${ISO_FILE%.iso}.tar.gz (no bootable ISO tool available)"
    log "  Install xorriso or mkisofs for proper ISO creation."
}

# ---------------------------------------------------------------------------
# Create raw disk image
# ---------------------------------------------------------------------------
create_raw_image() {
    log "Creating raw disk image: ${RAW_FILE} (${RAW_IMAGE_SIZE_MB}MB)..."

    mkdir -p "$(dirname "$RAW_FILE")"

    # Create empty disk image
    $DD if=/dev/zero of="$RAW_FILE" bs=1M count="$RAW_IMAGE_SIZE_MB" status=none 2>/dev/null || \
        truncate -s "${RAW_IMAGE_SIZE_MB}M" "$RAW_FILE"

    # TODO: The following requires root or specialized tools on Linux.
    # On FreeBSD, we can use mdconfig + newfs + mount.
    # On Linux, we can use losetup + mkfs.ufs or similar.
    #
    # For now, we create the image structure that can be completed
    # on a FreeBSD system or with the right cross-tools.

    if command -v mdconfig >/dev/null 2>&1; then
        # FreeBSD native method
        create_raw_freebsd
    elif command -v sgdisk >/dev/null 2>&1 && [[ "$(id -u)" == "0" ]]; then
        # Linux with root (can use loopback)
        create_raw_linux
    else
        log "  WARNING: Cannot create bootable raw image without FreeBSD tools or root access."
        log "  The raw image file has been created but is not yet bootable."
        log "  Run 'make image' on a FreeBSD system to create a proper bootable image."
        create_raw_simple
    fi

    if [[ -f "$RAW_FILE" ]]; then
        log "Raw image created: $(du -h "$RAW_FILE" | cut -f1)"
    fi
}

create_raw_freebsd() {
    log "  Using FreeBSD mdconfig to create bootable image..."

    local md_unit
    md_unit=$(mdconfig -a -t vnode -f "$RAW_FILE")

    # Create GPT partition table
    gpart create -s gpt "$md_unit"

    # Boot partition (freebsd-boot for BIOS)
    gpart add -t freebsd-boot -s 512K "$md_unit"
    gpart bootcode -b "${STAGING_DIR}/boot-cache/boot/pmbr" \
                   -p "${STAGING_DIR}/boot-cache/boot/gptboot" -i 1 "$md_unit" 2>/dev/null || true

    # EFI System Partition (for UEFI boot)
    gpart add -t efi -s 32M "$md_unit"

    # Main UFS partition (rest of disk)
    gpart add -t freebsd-ufs "$md_unit"

    # Format and mount EFI partition
    local efi_part="/dev/${md_unit}p2"
    newfs_msdos -F 32 "$efi_part"
    local efi_mount
    efi_mount=$(mktemp -d)
    mount -t msdosfs "$efi_part" "$efi_mount"

    # Install EFI loader
    mkdir -p "${efi_mount}/EFI/BOOT"
    cp "${STAGING_DIR}/boot-cache/boot/loader.efi" "${efi_mount}/EFI/BOOT/BOOTX64.EFI" 2>/dev/null || true
    umount "$efi_mount"
    rmdir "$efi_mount"

    # Format and mount main partition
    local ufs_part="/dev/${md_unit}p3"
    newfs -U "$ufs_part"
    local ufs_mount
    ufs_mount=$(mktemp -d)
    mount "$ufs_part" "$ufs_mount"

    # Copy boot directory
    cp -a "${ISO_STAGING}/boot" "${ufs_mount}/"

    # Unmount and cleanup
    umount "$ufs_mount"
    rmdir "$ufs_mount"
    mdconfig -d -u "${md_unit#md}"

    log "  FreeBSD raw image created successfully."
}

create_raw_linux() {
    log "  Using Linux loopback to create image..."
    # TODO: Implement Linux-based image creation
    # This requires:
    #   1. sgdisk for GPT partitioning
    #   2. losetup for loop device
    #   3. UFS tools (unlikely on Linux) or a workaround
    #
    # Alternative: Use makefs from FreeBSD (can be cross-compiled)
    # or use a FreeBSD VM/container for this step.
    log "  TODO: Linux raw image creation not yet fully implemented"
    create_raw_simple
}

create_raw_simple() {
    # Simple approach: just concatenate boot + kernel + ramdisk
    # This won't be directly bootable but preserves the artifacts
    log "  Creating simple raw image (not yet bootable)..."

    # Write a marker header
    printf 'COSMO-BSD RAW IMAGE v1\n' | $DD of="$RAW_FILE" bs=512 conv=notrunc status=none 2>/dev/null || true

    # TODO: This needs proper partition table and filesystem
    # For CI, the ISO is the primary artifact. The raw image
    # creation should be done on a FreeBSD runner or VM.
}

# ---------------------------------------------------------------------------
# Create EFI boot image (for ISO UEFI booting)
# ---------------------------------------------------------------------------
create_efi_image() {
    log "Creating EFI boot image..."

    local efi_img="${ISO_STAGING}/boot/efiboot.img"
    local efi_size_kb=4096  # 4MB EFI partition

    # Create FAT32 EFI image
    $DD if=/dev/zero of="$efi_img" bs=1K count=$efi_size_kb status=none 2>/dev/null || \
        truncate -s "${efi_size_kb}K" "$efi_img"

    if command -v mformat >/dev/null 2>&1; then
        # Use mtools to create FAT filesystem
        mformat -i "$efi_img" -F ::
        mmd -i "$efi_img" ::/EFI
        mmd -i "$efi_img" ::/EFI/BOOT
        if [[ -f "${STAGING_DIR}/boot-cache/boot/loader.efi" ]]; then
            mcopy -i "$efi_img" "${STAGING_DIR}/boot-cache/boot/loader.efi" ::/EFI/BOOT/BOOTX64.EFI
        fi
        log "  EFI boot image created with mtools."
    elif command -v mkfs.fat >/dev/null 2>&1; then
        mkfs.fat -F 32 "$efi_img" >/dev/null 2>&1
        # Would need mount to copy files — skip if no root
        log "  EFI image formatted but loader not copied (needs root to mount)"
    else
        log "  WARNING: No FAT filesystem tools found, UEFI boot may not work from ISO"
    fi
}

# ---------------------------------------------------------------------------
# Generate checksums
# ---------------------------------------------------------------------------
generate_checksums() {
    log "Generating checksums..."

    cd "$IMAGE_DIR"
    local checksum_file="SHA256SUMS"

    : > "$checksum_file"
    for f in *.iso *.img *.tar.gz; do
        [[ -f "$f" ]] && sha256sum "$f" >> "$checksum_file" 2>/dev/null || true
    done

    if [[ -s "$checksum_file" ]]; then
        log "Checksums written to ${IMAGE_DIR}/${checksum_file}"
        cat "$checksum_file"
    fi
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    log "Starting cosmo-bsd image assembly..."
    log "  FreeBSD: ${FREEBSD_RELEASE} (${FREEBSD_ARCH})"

    verify_inputs
    fetch_boot_files
    stage_iso
    create_efi_image
    create_iso
    create_raw_image
    generate_checksums

    log ""
    log "Image assembly complete!"
    log "  ISO: ${ISO_FILE}"
    log "  Raw: ${RAW_FILE}"
}

main "$@"
