# Cosmopolitan APE Userland Inventory

> **Date**: 2026-02-04  
> **Purpose**: Complete inventory of existing APE (Actually Portable Executable) binaries  
> available in the Cosmopolitan ecosystem for building a BSD/Linux userland.  
> **Sources**: cosmo.zip/pub/cosmos/bin/, jart/cosmopolitan repo, ahgamut/superconfigure,  
> third-party projects.

---

## Table of Contents

1. [Executive Summary](#1-executive-summary)
2. [Cosmos Binary Catalog](#2-cosmos-binary-catalog)
3. [Third-Party APE Builds](#3-third-party-ape-builds)
4. [Superconfigure Ecosystem](#4-superconfigure-ecosystem)
5. [FreeBSD Compatibility](#5-freebsd-compatibility)
6. [Gaps Analysis](#6-gaps-analysis)
7. [Build Feasibility](#7-build-feasibility)
8. [Recommendations](#8-recommendations)

---

## 1. Executive Summary

The Cosmopolitan ecosystem already provides an **remarkably complete** userland. As of
2026-02-04, **cosmo.zip/pub/cosmos/bin/** hosts **~180 pre-built APE binaries** covering
coreutils, shells, editors, compilers, scripting languages, compression, networking, and more.

The `ahgamut/superconfigure` project provides reproducible build recipes for even more
software including OpenSSH, Git, GnuPG, tmux, GCC, and GUI libraries.

**Key finding**: ~80% of a traditional BSD userland already exists as APE binaries.
The remaining gaps (init system, networking daemons, service management) are solvable.

---

## 2. Cosmos Binary Catalog

All binaries below are available at `https://cosmo.zip/pub/cosmos/bin/` and are
fat APE binaries (x86_64 + aarch64) running on Linux, macOS, Windows, FreeBSD,
OpenBSD, and NetBSD.

### 2.1 GNU Coreutils (Complete Set) ✅

The entire GNU Coreutils suite is available as individual APE binaries:

| Binary | Size | Notes |
|--------|------|-------|
| `[` (test) | 849K | Test expression evaluator |
| `b2sum` | 900K | BLAKE2 checksums |
| `base32` | 866K | Base32 encode/decode |
| `base64` | 866K | Base64 encode/decode |
| `basename` | 816K | Strip directory from filename |
| `basenc` | 867K | Base encoding |
| `cat` | 867K | Concatenate files |
| `chcon` | 1.0M | Change SELinux context |
| `chgrp` | 1.1M | Change group ownership |
| `chmod.ape` | 1.0M | Change permissions |
| `chown` | 1.1M | Change ownership |
| `chroot` | 1.0M | Change root directory |
| `cksum` | 1.0M | Checksum and count |
| `comm` | 867K | Compare sorted files |
| `cp.ape` | 1.1M | Copy files |
| `csplit` | 1.0M | Context split |
| `cut` | 969K | Cut fields from lines |
| `date` | 1.0M | Display/set date |
| `dd.ape` | 902K | Convert and copy |
| `df` | 1.1M | Disk free space |
| `dir` | 1.3M | List directory |
| `dircolors` | 917K | Color setup for ls |
| `dirname` | 816K | Strip last component |
| `du` | 1.5M | Disk usage |
| `echo.ape` | 798K | Display a line |
| `env` | 867K | Run in modified environment |
| `expand` | 867K | Convert tabs to spaces |
| `expr` | 1.3M | Evaluate expressions |
| `factor` | 1.3M | Factor numbers |
| `false` | 798K | Return failure |
| `fmt` | 867K | Format paragraphs |
| `fold` | 866K | Wrap lines |
| `groups` | 951K | Show groups |
| `head` | 866K | First lines of file |
| `id` | 968K | User/group IDs |
| `install` | 1.3M | Copy and set attributes |
| `join` | 868K | Join lines of two files |
| `kill` | 849K | Send signals |
| `link` | 832K | Create a link |
| `ln` | 920K | Make links |
| `logname` | 816K | Login name |
| `ls` | 1.3M | List directory contents |
| `md5sum` | 867K | MD5 checksums |
| `mkdir.ape` | 868K | Make directories |
| `mkfifo` | 849K | Make FIFOs |
| `mknod` | 849K | Make device nodes |
| `mktemp` | 850K | Make temporary files |
| `mv.ape` | 1.2M | Move/rename files |
| `nice` | 850K | Run with modified priority |
| `nl` | 1.0M | Number lines |
| `nohup` | 850K | Immune to hangups |
| `nproc` | 850K | Number of processors |
| `numfmt` | 1.0M | Format numbers |
| `od` | 935K | Octal dump |
| `paste` | 866K | Merge file lines |
| `pathchk` | 849K | Check pathnames |
| `pinky` | 1.3M | Lightweight finger |
| `pr` | 1.0M | Paginate for printing |
| `printenv` | 816K | Print environment |
| `printf.ape` | 1.2M | Format and print |
| `ptx` | 1.1M | Permuted index |
| `pwd` | 849K | Print working directory |
| `readlink` | 867K | Print symlink target |
| `realpath` | 867K | Print resolved path |
| `rm.ape` | 1.0M | Remove files |
| `rmdir` | 850K | Remove directories |
| `runcon` | 816K | Run with SELinux context |
| `seq` | 883K | Print number sequence |
| `sha1sum` | 867K | SHA-1 checksums |
| `sha224sum` | 900K | SHA-224 checksums |
| `sha256sum` | 900K | SHA-256 checksums |
| `sha384sum` | 900K | SHA-384 checksums |
| `sha512sum` | 900K | SHA-512 checksums |
| `shred` | 902K | Overwrite file |
| `shuf` | 884K | Shuffle lines |
| `sleep` | 883K | Delay execution |
| `sort` | 1.3M | Sort lines |
| `split` | 936K | Split files |
| `stat` | 1.2M | File status |
| `stty` | 923K | Terminal settings |
| `sum` | 867K | Checksum and blocks |
| `sync` | 849K | Sync filesystem |
| `tac` | 1.0M | Reverse cat |
| `tail` | 951K | Last lines of file |
| `tee` | 867K | Tee pipe fitting |
| `test` | 832K | Test expression |
| `timeout` | 986K | Run with time limit |
| `touch` | 1.0M | Change timestamps |
| `tr` | 867K | Translate characters |
| `true` | 798K | Return success |
| `truncate` | 849K | Shrink/extend file |
| `tsort` | 866K | Topological sort |
| `tty` | 849K | Print terminal name |
| `uname.ape` | 832K | System information |
| `unexpand` | 867K | Spaces to tabs |
| `uniq` | 867K | Remove duplicates |
| `unlink` | 832K | Remove file |
| `uptime` | 977K | System uptime |
| `users` | 935K | Logged-in users |
| `vdir` | 1.3M | Verbose dir listing |
| `wall` | 853K | Write to all users |
| `wc` | 885K | Word count |
| `who` | 1.2M | Who is logged in |
| `whoami` | 934K | Effective user ID |
| `yes` | 816K | Repeat a string |

### 2.2 Shells ✅

| Binary | Size | Notes |
|--------|------|-------|
| `bash` | 5.9M | GNU Bash — full-featured shell |
| `dash` | 1.4M | Debian Almquist Shell — fast, POSIX |
| `zsh` | 8.2M | Z Shell — feature-rich interactive shell |
| `unbourne` | 1.1M | Cosmopolitan's built-in POSIX shell |

### 2.3 Text Processing & Search ✅

| Binary | Size | Notes |
|--------|------|-------|
| `awk` | 1.6M | One True Awk (Brian Kernighan's) |
| `sed` | 1.6M | GNU sed stream editor |
| `grep` | 1.8M | GNU grep with PCRE support |
| `diff` | 1.7M | GNU diff |
| `diff3` | 1.2M | Three-way diff |
| `sdiff` | 1.2M | Side-by-side diff |
| `patch` | 1.7M | Apply patches |
| `jq` | 2.8M | JSON processor |
| `less` | 4.0M | Pager (with ncurses) |
| `tidy` | 2.2M | HTML tidy |

### 2.4 File Management ✅

| Binary | Size | Notes |
|--------|------|-------|
| `find` | 1.7M | GNU find |
| `locate` | 1.1M | Locate files |
| `xargs` | 972K | Build command lines |
| `tree` | 1.1M | Directory tree display |
| `file` | 2.6M | File type identification |
| `which` | 883K | Locate commands |
| `rsync` | 8.1M | Remote file sync |

### 2.5 Compression & Archiving ✅

| Binary | Size | Notes |
|--------|------|-------|
| `tar` | 2.5M | Tape archiver (libarchive-based) |
| `gzip.ape` | 1.1M | GNU gzip |
| `bzip2` | 857K | bzip2 compression |
| `bzip3` | 865K | Next-gen bzip |
| `lz4` | 1.8M | LZ4 fast compression |
| `lzip` | 1.3M | Lzip compression |
| `zstd` | 3.6M | Zstandard compression |
| `brotli` | 2.5M | Brotli compression |
| `pigz` | 1.5M | Parallel gzip |
| `zip` | 1.9M | ZIP archiver |
| `unzip` | 1.2M | ZIP extractor |
| `ect` | 4.9M | Efficient Compression Tool |

### 2.6 Editors ✅

| Binary | Size | Notes |
|--------|------|-------|
| `vim` | 18.5M | Vi IMproved |
| `nano` | 4.4M | GNU nano |
| `emacs` | 75.1M | GNU Emacs (!) |
| `emacsclient` | 51.5M | Emacs client |

### 2.7 Networking ✅

| Binary | Size | Notes |
|--------|------|-------|
| `curl` | 8.0M | cURL with TLS (mbedTLS) |
| `wget` | 6.6M | GNU Wget |
| `whois` | 921K | WHOIS client |
| `links` | 11.3M | Text web browser |

### 2.8 Servers ✅

| Binary | Size | Notes |
|--------|------|-------|
| `redbean` | 6.4M | HTTP server with Lua scripting (embeds TLS, SQLite, Lua) |
| `greenbean` | 828K | Minimal HTTP server |
| `blackholed` | 775K | DNS blackhole server |

### 2.9 Programming Languages ✅

| Binary | Size | Notes |
|--------|------|-------|
| `python` | 36.5M | CPython (built into cosmopolitan repo) |
| `pypack1` | 48.1M | Python package bundle 1 |
| `pypack2` | 37.6M | Python package bundle 2 |
| `lua` | 2.6M | Lua 5.4 |
| `janet` | 3.2M | Janet language |
| `berry` | 4.8M | Berry scripting language |
| `tclsh8.6` | 5.6M | Tcl 8.6 |
| `php` | 12.7M | PHP interpreter |
| `bc` | 968K | Calculator language |
| `scrapscript` | 23.5M | Scrapscript language |

### 2.10 Databases ✅

| Binary | Size | Notes |
|--------|------|-------|
| `sqlite3` | 5.0M | SQLite3 CLI |
| `datasette` | 38.9M | Datasette (Python-based data explorer) |

### 2.11 Build Tools ✅

| Binary | Size | Notes |
|--------|------|-------|
| `make` | 1.7M | GNU Make |
| `gmake` | 1.6M | GNU Make (alternate name) |
| `ninja` | 7.4M | Ninja build system |
| `ctags` | 1.9M | Universal ctags |
| `nasm` | 4.2M | Netwide Assembler |
| `ndisasm` | 2.7M | NASM disassembler |
| `clang-format` | 7.3M | Code formatter |
| `gperf` | 1.2M | Perfect hash generator |

### 2.12 System Utilities

| Binary | Size | Notes |
|--------|------|-------|
| `script` | 882K | Record terminal session |
| `pledge` | 759K | Cosmopolitan pledge(2) sandbox |
| `assimilate` | 786K | Convert APE to native ELF/Mach-O/PE |
| `cpuid` | 633K | CPU identification |
| `rusage` | 711K | Measure resource usage |
| `verynice` | 581K | Nice wrapper |
| `mktemper` | 561K | Temp file creator |
| `ttyinfo` | 746K | Terminal info |

### 2.13 PDF Tools

| Binary | Size | Notes |
|--------|------|-------|
| `pdftotext` | 5.4M | PDF to text |
| `pdftops` | 7.5M | PDF to PostScript |
| `pdftoppm` | 7.1M | PDF to PPM |
| `pdftopng` | 7.5M | PDF to PNG |
| `pdftohtml` | 7.8M | PDF to HTML |
| `pdfinfo` | 5.2M | PDF information |
| `pdffonts` | 5.2M | PDF font info |
| `pdfimages` | 5.2M | Extract PDF images |
| `pdfdetach` | 5.2M | Extract PDF attachments |

### 2.14 APE Loaders & Infrastructure

| Binary | Size | Notes |
|--------|------|-------|
| `ape-x86_64.elf` | 9.2K | APE loader for Linux/BSD x86_64 |
| `ape-aarch64.elf` | 8.3K | APE loader for Linux/BSD aarch64 |
| `ape-arm64.elf` | 8.3K | APE loader for Linux/BSD arm64 |
| `ape-x86_64.macho` | 9.2K | APE loader for macOS x86_64 |

### 2.15 Multimedia & Misc

| Binary | Size | Notes |
|--------|------|-------|
| `sox` | 8.3M | Sound eXchange audio processor |
| `printimage` | 1.2M | Print images in terminal |
| `printvideo` | 2.2M | Print video in terminal |
| `romanize` | 640K | Unicode romanization |
| `art` | 1.0M | ASCII art generator |
| `nesemu1` | 2.4M | NES emulator |
| `nethack` | 8.4M | NetHack roguelike |
| `hangman` | 761K | Hangman game |
| `life` | 879K | Game of Life |
| `google-java-format` | 62.8M | Java formatter |
| `ddrescue` | 1.9M | Data recovery tool |
| `ddrescuelog` | 1.8M | ddrescue log tool |

---

## 3. Third-Party APE Builds

### 3.1 cosmo-python (metaist)

**Repository**: https://github.com/metaist/cosmo-python  
**Latest Release**: 20260119-034107

Available Python APE binaries:
- `python-3.10.19-cosmo.com`
- `python-3.11.14-cosmo.com`
- `python-3.12.12-cosmo.com`
- `python-3.13.11-cosmo.com`
- `python-3.14.2-cosmo.com`

**Significance**: Full CPython 3.10-3.14 as single-file APE binaries. These are
standalone — no system Python required. Extremely valuable for scripting in a
minimal userland.

### 3.2 llamafile (Mozilla/Ocho)

**Repository**: https://github.com/Mozilla-Ocho/llamafile  
**Latest Release**: 0.9.3

Available APE binaries:
| Binary | Size | Purpose |
|--------|------|---------|
| `llamafile-0.9.3` | 308M | LLM inference engine (bundles model) |
| `llamafile-0.9.3.zip` | 500M | Complete package |
| `llamafile-bench-0.9.3` | 9.0M | Benchmark tool |
| `llamafiler-0.9.3` | 10.5M | LLM HTTP server |
| `localscore-0.9.3` | 380M | Local scoring tool |
| `sdfile-0.9.3` | 15.6M | Stable Diffusion inference |
| `whisperfile-0.9.3` | 301M | Whisper speech-to-text |
| `zipalign-0.9.3` | 694K | ZIP alignment utility |

**Significance**: AI inference completely portable. llamafiler provides an HTTP API.

### 3.3 sqlite.com (Cosmopolitan Build)

SQLite3 is built directly into the Cosmopolitan repo (`third_party/sqlite3/`)
and ships as `sqlite3` on cosmo.zip. This is the official SQLite CLI compiled
with Cosmopolitan Libc.

### 3.4 Redbean Web Server

Redbean is built into the Cosmopolitan repo (`tool/net/`). It's a remarkable
all-in-one HTTP server embedding:
- Lua 5.4 scripting
- SQLite3 database
- mbedTLS for HTTPS
- Static file serving from ZIP store
- MaxMind GeoIP support

**Significance for cosmo-bsd**: Redbean can serve as the entire web stack.

### 3.5 Blink (x86-64 Emulator)

**Location**: https://cosmo.zip/pub/blink/  
Blink is jart's x86-64 virtual machine / emulator, also built with
Cosmopolitan. Can run x86-64 Linux binaries on other architectures.

---

## 4. Superconfigure Ecosystem

**Repository**: https://github.com/ahgamut/superconfigure  
**Maintainer**: ahgamut (Cosmopolitan contributor)

Superconfigure provides reproducible build recipes for cross-compiling software
with cosmocc. This is **the** reference for porting additional software.

### 4.1 CLI Tools (cli/)

| Package | Notes |
|---------|-------|
| `bash` | GNU Bash |
| `bc` | Calculator |
| `cmake` | Build system |
| `coreutils` | GNU Coreutils (full suite) |
| `dash` | POSIX shell |
| `ddrescue` | Data recovery |
| `diffutils` | diff/cmp/sdiff/diff3 |
| `ect` | Compression optimizer |
| `ent` | Entropy checker |
| `file` | File type detection |
| `findutils` | find/locate/xargs |
| `gperf` | Hash function generator |
| `grep` | GNU grep |
| `jq` | JSON processor |
| `less` | Pager |
| `make` | GNU Make |
| `nasm` | Assembler |
| `ninja` | Build system |
| `patch` | Patch applier |
| `sed` | Stream editor |
| `sox` | Audio processor |
| `tesseract` | OCR engine |
| **`tmux`** | **Terminal multiplexer** |
| **`toybox`** | **Multi-call binary (busybox alternative!)** |
| `which` | Command locator |
| `xpdf` | PDF toolkit |
| `zsh` | Z Shell |

### 4.2 Web/Network Tools (web/)

| Package | Notes |
|---------|-------|
| `curl` | HTTP client with OpenSSL |
| `git` | Version control (v2.42.0) |
| **`gnupg`** | **GPG encryption suite** |
| `links` | Text web browser |
| **`openssh`** | **SSH client & server (v9.7p1)** |
| `rsync` | Remote file sync |
| `wget` | HTTP downloader |

### 4.3 Languages (lang/)

| Package | Notes |
|---------|-------|
| `berry` | Berry scripting |
| `janet` | Janet language |
| `lua` | Lua 5.4 |
| `php` | PHP interpreter |
| `python` | CPython |
| `tcl` | Tcl 8.6 |

### 4.4 Editors (editor/)

| Package | Notes |
|---------|-------|
| `emacs` | GNU Emacs |
| `nano` | GNU nano |
| `vim` | Vi IMproved |

### 4.5 Compression (compress/)

| Package | Notes |
|---------|-------|
| `brotli` | Brotli compression |
| `bzip3` | bzip3 |
| `gzip` | GNU gzip |
| **`libarchive`** | **Multi-format archiver (bsdtar)** |
| `lunzip` | Lzip decompressor |
| `lz4` | LZ4 compression |
| `lzip` | Lzip compression |
| `lzlib` | Lzip library |
| `pigz` | Parallel gzip |
| `tar` | GNU tar / bsdtar |
| **`xz`** | **XZ Utils (lzma)** |

### 4.6 Compilers (compiler/)

| Package | Notes |
|---------|-------|
| `binutils` (x86_64, aarch64) | GNU Binutils |
| `gcc-11.2` | GCC 11.2 (patched for cosmo) |
| `gcc-12.3` | GCC 12.3 (patched for cosmo) |
| `gcc-14.1` | GCC 14.1 (patched for cosmo) |
| `gdb` (x86_64, aarch64) | GNU Debugger |
| `llvm` | LLVM/Clang |

### 4.7 Libraries (lib/)

Critical libraries available for linking:

| Library | Significance |
|---------|-------------|
| **`openssl`** | **TLS/crypto — full OpenSSL** |
| `libssh2` | SSH protocol library |
| `libsodium` | Modern crypto library |
| `ncurses` | Terminal UI library |
| `readline` | Line editing library |
| `libevent` | Event notification library |
| `libffi` | Foreign function interface |
| `libexpat` | XML parser |
| `libxml2` | XML parser (full) |
| `libxslt` | XSLT processor |
| `libyaml` | YAML parser |
| `libpng` | PNG image library |
| `libjpeg` | JPEG image library |
| `libtiff` | TIFF image library |
| `giflib` | GIF image library |
| `libwebp` | WebP image library |
| `freetype` | Font rendering |
| `fontconfig` | Font configuration |
| `fribidi` | Unicode bidirectional |
| `pcre` | Perl-compatible regex |
| `gmp` | GNU Multiple Precision |
| `mpfr` | Multi-precision floats |
| `mpc` | Multi-precision complex |
| `isl` | Integer set library |
| `nettle` | Crypto library |
| `gnutls` | GNU TLS |
| `leptonica` | Image processing |
| `alsa` | Audio interface |
| `cups` | Printing support |
| `flac` | FLAC audio codec |
| `lame` | MP3 encoder |
| `libmad` | MP3 decoder |
| `libogg` | Ogg container |
| `libvorbis` | Vorbis audio codec |
| `libgc` | Garbage collector |
| `gdbm` | Database manager |
| `libuuid` | UUID generation |
| `libpsl` | Public suffix list |
| `jansson` | JSON library |
| `oniguruma` | Regex library |

### 4.8 GUI (gui/) — Experimental

| Package | Notes |
|---------|-------|
| `SDL2` | Simple DirectMedia Layer |
| `libX11` | X11 protocol library |
| `libXau` | X auth library |
| `libXext` | X extensions |
| `libxcb` | X C Bindings |
| `xcb-proto` | XCB protocol |
| `xorgproto` | X.Org protocol headers |

---

## 5. FreeBSD Compatibility

### 5.1 Official Support Status: ✅ FIRST-CLASS

FreeBSD is a **fully supported** Cosmopolitan target. Evidence:

1. **APE Specification** (ape/specification.md) explicitly lists FreeBSD:
   - AMD64: Linux, macOS, Windows, **FreeBSD**, OpenBSD, NetBSD, BIOS
   - ARM64: Linux, macOS, **FreeBSD**, Windows (non-native)

2. **SUPPORT_VECTOR** in `libc/dce.h`:
   ```c
   #define _HOSTFREEBSD 32
   // x86_64: SUPPORT_VECTOR = 255 (all platforms)
   // aarch64: SUPPORT_VECTOR = (_HOSTLINUX | _HOSTXNU | _HOSTFREEBSD)
   ```
   FreeBSD is one of only THREE platforms supported on aarch64.

3. **Syscall Tables**: `libc/sysv/consts.sh` has a dedicated FreeBSD column
   for every syscall constant. `errno-freebsd.c` provides FreeBSD-specific
   error number mappings.

4. **APE Loader** (`ape/loader.c`):
   ```c
   // @fileoverview APE Loader for GNU/Systemd/XNU/FreeBSD/NetBSD/OpenBSD
   #define FREEBSD 32
   #define SupportsFreebsd() (SUPPORT_VECTOR & FREEBSD)
   #define IsFreebsd() (SupportsFreebsd() && os == FREEBSD)
   ```
   The loader detects FreeBSD at runtime and uses appropriate system calls.

### 5.2 APE Loader on FreeBSD

The APE format works on FreeBSD through **two mechanisms**:

1. **Shell Script Execution**: APE's MZ magic (`MZqFpD='`) is valid shell
   syntax. When executed, FreeBSD's `/bin/sh` interprets the header which
   contains bootstrap code to launch the APE loader.
   
   > Note from specification: "FreeBSD SH and Zsh impose a binary safety check
   > before handing off files that don't have a shebang to `/bin/sh`. That check
   > applies to the first line, which can't contain NUL characters." APE handles
   > this by ensuring the first line is NUL-free.

2. **binfmt_misc / APE Loader**: For better performance, install the APE loader:
   ```sh
   # Install APE loader on FreeBSD
   cp ape-x86_64.elf /usr/local/bin/ape
   # Register with the kernel
   ```

3. **Assimilation**: The `assimilate` tool can convert any APE binary into a
   native ELF binary, removing the polyglot overhead entirely. This is the
   recommended approach for a dedicated FreeBSD system.

### 5.3 Known FreeBSD Considerations

- **FreeBSD aarch64**: Supported in the SUPPORT_VECTOR — APE binaries work
  on FreeBSD/arm64 (e.g., on ARM servers or Raspberry Pi with FreeBSD).
- **FreeBSD shell quirk**: First line of APE must not contain NUL bytes
  (already handled by the APE format specification).
- **pledge(2)**: Cosmopolitan implements its own pledge/unveil inspired by
  OpenBSD, but these require Linux-specific seccomp or equivalent. On FreeBSD,
  Capsicum could be used but isn't currently mapped.
- **kqueue**: Cosmopolitan's event loop supports kqueue (FreeBSD's native
  event notification mechanism).

---

## 6. Gaps Analysis

### 6.1 What's PRESENT ✅

| Category | Status | Coverage |
|----------|--------|----------|
| Coreutils | ✅ Complete | 80+ binaries, full GNU coreutils |
| Shells | ✅ Complete | bash, dash, zsh, unbourne |
| Text processing | ✅ Complete | awk, sed, grep, diff, patch, jq |
| File management | ✅ Complete | find, locate, xargs, tree, rsync |
| Compression | ✅ Complete | tar, gzip, bzip2, xz, zstd, lz4, zip |
| Editors | ✅ Complete | vim, nano, emacs |
| Networking clients | ✅ Complete | curl, wget, links, whois |
| Programming languages | ✅ Rich | Python 3.10-3.14, Lua, PHP, Tcl, Janet |
| Database | ✅ Complete | SQLite3, datasette |
| HTTP server | ✅ Complete | redbean, greenbean |
| Build tools | ✅ Complete | make, ninja, gcc, gdb, nasm, cmake |
| Version control | ✅ Available | git (via superconfigure) |
| SSH | ✅ Available | OpenSSH 9.7p1 (via superconfigure) |
| Encryption | ✅ Available | GnuPG (via superconfigure) |
| Terminal multiplexer | ✅ Available | tmux (via superconfigure) |
| TLS/Crypto | ✅ Available | mbedTLS (in-tree), OpenSSL (superconfigure) |

### 6.2 What's MISSING ❌

#### 6.2.1 Init System ❌ (CRITICAL)

No APE init system exists. Options:

1. **Toybox init**: Toybox (available in superconfigure) includes a basic init.
   Build toybox with `CONFIG_INIT=y` to get `/sbin/init`. This is the
   **recommended approach** — toybox init is simple, battle-tested, and
   already has a Cosmopolitan build recipe.

2. **Custom minimal init**: Write a tiny C init (~200 lines) compiled with
   cosmocc. It just needs to:
   - Mount /proc, /sys, /dev (on Linux)
   - Set hostname
   - Start a shell or service manager
   - Reap zombies (wait on children)

3. **FreeBSD rc system**: On FreeBSD, the kernel's init hands off to
   `/etc/rc`. We could provide a minimal rc script set.

4. **sinit/minit**: Extremely minimal init implementations that could be
   trivially ported to cosmocc.

#### 6.2.2 Networking Configuration ❌ (CRITICAL for real hardware)

| Missing Tool | Purpose | Porting Difficulty |
|--------------|---------|-------------------|
| `ifconfig` / `ip` | Interface configuration | Medium — uses ioctl/netlink |
| `dhclient` / `dhcpcd` | DHCP client | Hard — daemon with state machine |
| `route` | Routing table | Medium — uses ioctl/netlink |
| `hostname` | Set hostname | Easy — sethostname() syscall |
| `ping` | ICMP echo | Easy — raw sockets |
| `traceroute` | Path tracing | Medium — raw sockets |
| `netstat` / `ss` | Network statistics | Medium — reads /proc/net |
| `iptables` / `pf` | Firewall | Hard — kernel-specific |
| `resolv.conf` | DNS configuration | Config file, not a binary |

**Recommended approach**: 
- Use toybox for `ifconfig`, `hostname`, `route`, `ping` — it includes all of these.
- For DHCP: either a static IP setup or port `dhcpcd` (pure C, no deps).
- DNS: Cosmopolitan already has DNS resolver support in libc.

#### 6.2.3 Service Management ❌ (IMPORTANT)

No service supervisor. Options:
1. **s6**: Minimal, dependency-free. Good candidate for cosmocc port.
2. **runit**: Simple, C-only, could be ported to cosmocc.
3. **Custom**: A simple process supervisor in C is ~500 lines.
4. **Shell scripts**: Traditional rc.d / init.d scripts work with any shell.

#### 6.2.4 Device Management ❌ (Linux-specific)

| Missing | Purpose | Notes |
|---------|---------|-------|
| `mdev` (toybox/busybox) | Device node creation | Needed on Linux, FreeBSD has devfs |
| `udev` rules | Auto-detection | Linux-specific; FreeBSD uses devd |

**FreeBSD advantage**: FreeBSD's devfs automatically manages /dev. No userspace
device manager needed.

#### 6.2.5 User/Auth Management ⚠️ (PARTIAL)

| Tool | Status | Notes |
|------|--------|-------|
| `login` | ❌ Missing | Needed for multi-user |
| `passwd` | ❌ Missing | Password management |
| `su` / `sudo` | ❌ Missing | Privilege escalation |
| `useradd`/`userdel` | ❌ Missing | User management |
| `getty` | ❌ Missing | Terminal login |
| `id`, `whoami`, `groups` | ✅ Present | In coreutils |

**Recommendation**: Toybox provides `login`, `passwd`, `su`, `getty`. For sudo,
consider porting `doas` (OpenBSD's simpler alternative, ~1000 lines of C).

#### 6.2.6 Package Management ⚠️ (DESIGN DECISION)

APE binaries are **self-contained** — no shared libraries, no dependencies.
This fundamentally changes the package management equation:

**Option A: No package manager (recommended for v1)**
- Just drop APE binaries into `/usr/bin/`
- Use `curl` or `wget` to fetch from cosmo.zip
- A simple shell script can manage "packages"

**Option B: Minimal package manager**
- Simple manifest file (JSON/TOML) listing binaries + SHA256
- Script that downloads from cosmo.zip and verifies checksums
- Think `brew` but much simpler — no dependencies to resolve

**Option C: Use `apk` or similar**
- Alpine's apk-tools could potentially be ported to cosmocc
- Overkill for APE binaries but familiar UX

#### 6.2.7 Filesystem Utilities ⚠️ (PARTIAL)

| Tool | Status | Notes |
|------|--------|-------|
| `mount` / `umount` | ❌ Missing | Toybox has these |
| `fsck` | ❌ Missing | Filesystem-specific |
| `mkfs.*` | ❌ Missing | Filesystem-specific |
| `fdisk` / `gdisk` | ❌ Missing | Partition management |
| `swapon` / `swapoff` | ❌ Missing | Swap management |

#### 6.2.8 Kernel/Boot ❌ (OUT OF SCOPE for cosmo-bsd?)

APE runs on TOP of a kernel. cosmo-bsd would use:
- **FreeBSD kernel** (stock, unmodified)
- **Linux kernel** (stock, with APE loader in binfmt_misc)

The kernel and bootloader are NOT APE territory.

---

## 7. Build Feasibility

### 7.1 cosmocc Cross-Compilation

**cosmocc** is Cosmopolitan's cross-compiler toolchain. It's a GCC/Clang
wrapper that produces fat APE binaries.

```sh
# Available at cosmo.zip/pub/cosmos/zip/cosmocc.zip (222MB)
# Produces binaries that run on ALL supported platforms simultaneously
cosmocc -o hello hello.c
# Result runs on: Linux, macOS, Windows, FreeBSD, OpenBSD, NetBSD
```

**What cosmocc can build**:
- Any POSIX-conforming C program
- Most autotools-based projects (with minor patches)
- C++ programs (libcxx included)
- Programs using: pthreads, sockets, signals, mmap, fork, exec, etc.

**What cosmocc CANNOT easily build**:
- Programs requiring dynamic linking (dlopen)
- Programs with Linux-specific kernel interfaces (cgroups, namespaces)
- Programs using platform-specific GUI (X11 works via superconfigure)

### 7.2 Proven Build Recipes

The **superconfigure** repository proves these builds work:

| Category | Proven Examples |
|----------|----------------|
| Shells | bash, dash, zsh |
| Coreutils | GNU coreutils (full) |
| Network | curl, wget, openssh, git, rsync, gnupg |
| Editors | vim, nano, emacs |
| Languages | Python, Lua, PHP, Tcl, Janet |
| Compression | All major formats |
| Build | GCC, GDB, Binutils, CMake, Ninja |
| Libraries | OpenSSL, ncurses, readline, libevent, etc. |

### 7.3 Porting Effort Estimates for Missing Tools

| Tool | Effort | Rationale |
|------|--------|-----------|
| Toybox (full) | **Low** | Already in superconfigure |
| doas | **Low** | ~1000 lines C, no deps |
| dhcpcd | **Medium** | ~15K lines C, some OS-specific bits |
| runit | **Low** | Simple C, minimal deps |
| s6 | **Medium** | More complex but well-structured |
| mdev | **Low** | Already in toybox |
| dropbear SSH | **Medium** | Alternative to OpenSSH, smaller |

### 7.4 The Toybox Opportunity

**Toybox** (already has a cosmo build recipe!) is a multi-call binary providing:
- `init`, `getty`, `login`, `passwd`, `su`
- `ifconfig`, `route`, `hostname`, `ping`, `netstat`
- `mount`, `umount`, `fsck`, `mkfs.vfat`, `fdisk`
- `syslogd`, `klogd`
- `ps`, `top`, `kill`, `free`, `uptime`, `dmesg`
- `insmod`, `rmmod`, `lsmod`, `modprobe`
- `mdev` (device manager)
- `crontab`, `crond`

A single toybox APE binary could fill almost ALL remaining gaps.

---

## 8. Recommendations

### 8.1 Phase 1: Minimal Bootable System

Download these from cosmo.zip (all already exist):

```
/bin/
  bash          # Primary shell
  dash          # POSIX shell (fast, for scripts)
  cat cp mv rm mkdir rmdir ls chmod chown  # Core file ops
  grep sed awk  # Text processing
  find xargs    # File finding
  tar gzip      # Archiving
  less          # Pager
  curl          # Networking
  sqlite3       # Database

/usr/bin/
  vim           # Editor
  python        # Scripting
  make          # Build system
  git           # Version control (from superconfigure)
  ssh           # Remote access (from superconfigure)
  tmux          # Terminal multiplexer
```

### 8.2 Phase 2: Build Missing Pieces

1. **Build toybox as APE** (recipe exists in superconfigure):
   - Provides init, networking tools, system management
   - Single binary, massive coverage

2. **Build OpenSSH as APE** (recipe exists in superconfigure):
   - ssh, sshd, ssh-keygen, scp, sftp

3. **Write minimal init** or use toybox init

4. **Write simple package manager** (shell script + manifest)

### 8.3 Phase 3: Polish

1. Port `doas` for privilege escalation
2. Port `dhcpcd` for DHCP
3. Create `/etc` configuration templates
4. Write boot scripts (rc.d or similar)
5. Create installation media builder

### 8.4 FreeBSD-Specific Strategy

**Recommendation: Target FreeBSD first.**

Rationale:
- FreeBSD has devfs (no mdev needed)
- FreeBSD has a clean rc system
- FreeBSD kernel is simpler to configure for minimal systems
- APE binaries have first-class FreeBSD support on both x86_64 and aarch64
- The `assimilate` tool can convert APE → native ELF for performance
- FreeBSD's ports collection can provide anything we can't build with cosmocc

### 8.5 Total Binary Count

| Source | Binary Count | Status |
|--------|-------------|--------|
| cosmo.zip/pub/cosmos/bin/ | ~180 | ✅ Ready to download |
| superconfigure (additional) | ~30 | ✅ Build recipes ready |
| cosmo-python | 5 | ✅ Ready to download |
| llamafile suite | 7 | ✅ Ready to download |
| Needs porting | ~10 | ⚠️ init, networking, auth |

**Total available**: ~220+ APE binaries  
**Total needed additionally**: ~10 binaries (mostly from toybox)

---

## Appendix A: Quick Download Script

```sh
#!/bin/sh
# Download core cosmo-bsd userland from cosmo.zip
BASE="https://cosmo.zip/pub/cosmos/bin"
DEST="/usr/local/cosmo/bin"
mkdir -p "$DEST"

# Shells
for b in bash dash zsh; do
  curl -fsSL "$BASE/$b" -o "$DEST/$b" && chmod +x "$DEST/$b"
done

# Coreutils (essential subset)
for b in cat cp mv rm mkdir rmdir ls chmod chown ln touch head tail \
         wc sort uniq cut tr tee date env test true false echo.ape \
         printf.ape basename dirname readlink realpath mktemp; do
  curl -fsSL "$BASE/$b" -o "$DEST/$b" && chmod +x "$DEST/$b"
done

# Text processing
for b in grep sed awk diff patch jq less; do
  curl -fsSL "$BASE/$b" -o "$DEST/$b" && chmod +x "$DEST/$b"
done

# File ops
for b in find xargs tar gzip.ape bzip2 zstd zip unzip file tree rsync; do
  curl -fsSL "$BASE/$b" -o "$DEST/$b" && chmod +x "$DEST/$b"
done

# Editors & tools
for b in vim nano curl wget sqlite3 python make; do
  curl -fsSL "$BASE/$b" -o "$DEST/$b" && chmod +x "$DEST/$b"
done

# APE infrastructure
for b in ape-x86_64.elf assimilate; do
  curl -fsSL "$BASE/$b" -o "$DEST/$b" && chmod +x "$DEST/$b"
done

echo "Downloaded cosmo-bsd core userland to $DEST"
```

## Appendix B: Architecture Decision Records

### ADR-001: APE vs Native ELF

**Decision**: Ship APE binaries by default, with `assimilate` available.

- APE: Maximum portability, same binary works on FreeBSD + Linux + macOS
- Native ELF: ~5% faster startup, smaller on disk (no other-OS code)
- Users on dedicated FreeBSD systems can run `assimilate` on everything

### ADR-002: GNU Coreutils vs Toybox vs Both

**Decision**: Use GNU Coreutils from cosmos for full compatibility, 
add toybox for system tools (init, networking) that coreutils lacks.

- GNU coreutils: Most compatible, best documentation, what scripts expect
- Toybox: Fills system administration gaps, smaller footprint option
- Both can coexist — GNU coreutils in /usr/bin, toybox for /sbin utilities

---

*This document will be updated as the cosmo-bsd project progresses.*
