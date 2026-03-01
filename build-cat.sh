#!/bin/sh
# Build FreeBSD cat with Cosmopolitan
set -e

CC="${CC:-cosmocc}"
CFLAGS="-mcosmo -Os -Wall -I. -D__FreeBSD__"

echo "=== Building cat with $CC ==="

# Minimal cat implementation compatible with cosmo
cat > cat_cosmo.c << 'CEOF'
/* cat - concatenate files (cosmo-compatible) */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <fcntl.h>

static int raw_cat(int fd) {
    static char buf[8192];
    ssize_t n;
    while ((n = read(fd, buf, sizeof(buf))) > 0) {
        if (write(STDOUT_FILENO, buf, n) != n) {
            return 1;
        }
    }
    return n < 0 ? 1 : 0;
}

int main(int argc, char *argv[]) {
    int rval = 0;
    
    if (argc == 1) {
        rval = raw_cat(STDIN_FILENO);
    } else {
        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "-") == 0) {
                rval |= raw_cat(STDIN_FILENO);
            } else {
                int fd = open(argv[i], O_RDONLY);
                if (fd < 0) {
                    fprintf(stderr, "cat: %s: %s\n", argv[i], strerror(errno));
                    rval = 1;
                } else {
                    rval |= raw_cat(fd);
                    close(fd);
                }
            }
        }
    }
    return rval;
}
CEOF

$CC $CFLAGS -o cat.com cat_cosmo.c
echo "Built: cat.com"
ls -la cat.com
