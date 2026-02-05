/*
 * cosmo-bsd.com — APE Launcher for cosmo-bsd
 * ============================================================================
 * This is an Actually Portable Executable that embeds (or downloads) the
 * cosmo-bsd disk image and launches it in QEMU or writes it to a device.
 *
 * Build: cosmocc -O2 -o cosmo-bsd.com src/launcher/main.c
 *
 * Usage:
 *   ./cosmo-bsd.com              # Boot in QEMU (auto-detect)
 *   ./cosmo-bsd.com boot         # Boot in QEMU
 *   ./cosmo-bsd.com write /dev/sdX   # Write to USB drive
 *   ./cosmo-bsd.com info         # Show image info
 *
 * TODO: This is a scaffold. Full implementation requires:
 *   - Embedded or sidecar image loading
 *   - QEMU detection and invocation across platforms
 *   - Safe device writing with confirmation
 * ============================================================================
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>

#ifndef COSMO_BSD_VERSION
#define COSMO_BSD_VERSION "dev"
#endif

#ifndef IMAGE_SIZE
#define IMAGE_SIZE 0
#endif

/* ---------------------------------------------------------------------------
 * Constants
 * ---------------------------------------------------------------------------*/
static const char *BANNER =
    "\n"
    "  ╔═══════════════════════════════════════════════════╗\n"
    "  ║              cosmo-bsd launcher                   ║\n"
    "  ║   FreeBSD kernel + APE userland                   ║\n"
    "  ║   Version: %-37s  ║\n"
    "  ╚═══════════════════════════════════════════════════╝\n"
    "\n";

/* ---------------------------------------------------------------------------
 * Find QEMU binary
 * ---------------------------------------------------------------------------*/
static const char *find_qemu(void) {
    /* Common QEMU binary names across platforms */
    static const char *candidates[] = {
        "qemu-system-x86_64",
        "/usr/bin/qemu-system-x86_64",
        "/usr/local/bin/qemu-system-x86_64",
        "/opt/homebrew/bin/qemu-system-x86_64",
        /* Windows paths (Cosmopolitan handles path translation) */
        "C:\\Program Files\\qemu\\qemu-system-x86_64.exe",
        "C:\\Program Files (x86)\\qemu\\qemu-system-x86_64.exe",
        NULL
    };

    for (int i = 0; candidates[i]; i++) {
        if (access(candidates[i], X_OK) == 0) {
            return candidates[i];
        }
    }

    /* Try PATH */
    if (system("qemu-system-x86_64 --version > /dev/null 2>&1") == 0) {
        return "qemu-system-x86_64";
    }

    return NULL;
}

/* ---------------------------------------------------------------------------
 * Find the image file (sidecar or embedded)
 * ---------------------------------------------------------------------------*/
static const char *find_image(const char *argv0) {
    static char path[4096];
    struct stat st;

    /* Look for image next to the executable */
    const char *base = strrchr(argv0, '/');
    if (!base) base = strrchr(argv0, '\\');
    if (base) {
        size_t dirlen = base - argv0;
        snprintf(path, sizeof(path), "%.*s/cosmo-bsd.img", (int)dirlen, argv0);
        if (stat(path, &st) == 0) return path;

        snprintf(path, sizeof(path), "%.*s/cosmo-bsd.iso", (int)dirlen, argv0);
        if (stat(path, &st) == 0) return path;
    }

    /* Look in current directory */
    if (stat("cosmo-bsd.img", &st) == 0) return "cosmo-bsd.img";
    if (stat("cosmo-bsd.iso", &st) == 0) return "cosmo-bsd.iso";

    /* Look in build directory */
    if (stat("build/image/cosmo-bsd.img", &st) == 0) return "build/image/cosmo-bsd.img";
    if (stat("build/image/cosmo-bsd.iso", &st) == 0) return "build/image/cosmo-bsd.iso";

    return NULL;
}

/* ---------------------------------------------------------------------------
 * Boot in QEMU
 * ---------------------------------------------------------------------------*/
static int cmd_boot(const char *argv0) {
    const char *qemu = find_qemu();
    if (!qemu) {
        fprintf(stderr, "Error: QEMU not found. Install qemu-system-x86_64.\n");
        fprintf(stderr, "\n");
        fprintf(stderr, "  Linux:   sudo apt install qemu-system-x86\n");
        fprintf(stderr, "  macOS:   brew install qemu\n");
        fprintf(stderr, "  FreeBSD: sudo pkg install qemu\n");
        fprintf(stderr, "  Windows: Download from https://www.qemu.org/download/\n");
        return 1;
    }

    const char *image = find_image(argv0);
    if (!image) {
        fprintf(stderr, "Error: cosmo-bsd image not found.\n");
        fprintf(stderr, "Expected: cosmo-bsd.iso or cosmo-bsd.img in current directory.\n");
        return 1;
    }

    printf("Booting cosmo-bsd with QEMU...\n");
    printf("  QEMU:  %s\n", qemu);
    printf("  Image: %s\n", image);
    printf("\n");

    /* Determine if ISO or raw */
    int is_iso = strstr(image, ".iso") != NULL;

    char cmd[8192];
    if (is_iso) {
        snprintf(cmd, sizeof(cmd),
            "%s -m 1024 -smp 2 -boot d -cdrom \"%s\" "
            "-serial mon:stdio -no-reboot",
            qemu, image);
    } else {
        snprintf(cmd, sizeof(cmd),
            "%s -m 1024 -smp 2 "
            "-drive file=\"%s\",format=raw "
            "-serial mon:stdio -no-reboot",
            qemu, image);
    }

    return system(cmd);
}

/* ---------------------------------------------------------------------------
 * Write image to device
 * ---------------------------------------------------------------------------*/
static int cmd_write(const char *argv0, const char *device) {
    const char *image = find_image(argv0);
    if (!image) {
        fprintf(stderr, "Error: cosmo-bsd image not found.\n");
        return 1;
    }

    /* Only use .img for writing */
    if (strstr(image, ".iso")) {
        fprintf(stderr, "Error: Use the .img file for writing to devices, not .iso\n");
        return 1;
    }

    printf("WARNING: This will DESTROY all data on %s!\n", device);
    printf("Image: %s\n", image);
    printf("\n");
    printf("Type 'yes' to continue: ");
    fflush(stdout);

    char confirm[16];
    if (!fgets(confirm, sizeof(confirm), stdin) || strncmp(confirm, "yes", 3) != 0) {
        printf("Aborted.\n");
        return 1;
    }

    char cmd[8192];
    snprintf(cmd, sizeof(cmd),
        "dd if=\"%s\" of=\"%s\" bs=4M status=progress conv=fsync",
        image, device);

    printf("Writing image...\n");
    int rc = system(cmd);
    if (rc == 0) {
        printf("\nDone! You can now boot from %s.\n", device);
    }
    return rc;
}

/* ---------------------------------------------------------------------------
 * Show info
 * ---------------------------------------------------------------------------*/
static int cmd_info(const char *argv0) {
    const char *image = find_image(argv0);

    printf("cosmo-bsd %s\n", COSMO_BSD_VERSION);
    printf("\n");
    printf("  FreeBSD kernel + Actually Portable Executable userland\n");
    printf("  Powered by Cosmopolitan Libc\n");
    printf("\n");

    if (image) {
        struct stat st;
        if (stat(image, &st) == 0) {
            printf("  Image:  %s\n", image);
            printf("  Size:   %.1f MB\n", (double)st.st_size / (1024 * 1024));
        }
    } else {
        printf("  Image:  Not found (place cosmo-bsd.img alongside this binary)\n");
    }

    const char *qemu = find_qemu();
    printf("  QEMU:   %s\n", qemu ? qemu : "Not found");
    printf("\n");

    return 0;
}

/* ---------------------------------------------------------------------------
 * Usage
 * ---------------------------------------------------------------------------*/
static void usage(void) {
    printf("Usage: cosmo-bsd.com [command] [options]\n");
    printf("\n");
    printf("Commands:\n");
    printf("  boot              Boot cosmo-bsd in QEMU (default)\n");
    printf("  write <device>    Write image to a device (e.g., /dev/sdX)\n");
    printf("  info              Show image and system info\n");
    printf("  help              Show this help message\n");
    printf("\n");
}

/* ---------------------------------------------------------------------------
 * Main
 * ---------------------------------------------------------------------------*/
int main(int argc, char *argv[]) {
    printf(BANNER, COSMO_BSD_VERSION);

    if (argc < 2) {
        /* Default: boot */
        return cmd_boot(argv[0]);
    }

    const char *cmd = argv[1];

    if (strcmp(cmd, "boot") == 0) {
        return cmd_boot(argv[0]);
    } else if (strcmp(cmd, "write") == 0) {
        if (argc < 3) {
            fprintf(stderr, "Error: 'write' requires a device path.\n");
            fprintf(stderr, "Usage: cosmo-bsd.com write /dev/sdX\n");
            return 1;
        }
        return cmd_write(argv[0], argv[2]);
    } else if (strcmp(cmd, "info") == 0) {
        return cmd_info(argv[0]);
    } else if (strcmp(cmd, "help") == 0 || strcmp(cmd, "--help") == 0 || strcmp(cmd, "-h") == 0) {
        usage();
        return 0;
    } else {
        fprintf(stderr, "Unknown command: %s\n", cmd);
        usage();
        return 1;
    }
}
