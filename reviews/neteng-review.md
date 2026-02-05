# Network Engineering & Jail Architecture Review — cosmo-bsd

> **Reviewer**: Network & Systems Infrastructure Agent (neteng)  
> **Date**: 2026-02-04  
> **Scope**: Network stack, jail networking, daemon IPC, firewall/security, remote management, performance  
> **Files reviewed**: README.md, KERNEL.md, USERLAND.md, DAEMON_ARCHITECTURE.md, DEPENGUINATOR.md, BUILD.md, TESTING.md, Makefile, COSMO-BSD-EXAMPLE, main.c, all daemon sources (llmd, hookd, skilld, mcpd, reasond, agentd), common headers (sock.h, log.h, json.h), build-image.sh, build-ramdisk.sh  
> **Cross-reference**: ASM agent review (asm-review.md)

---

## Executive Summary

The cosmo-bsd network architecture is ambitious but has significant gaps. The kernel config is missing critical networking features for a "portable datacenter" claim (no pf, no VIMAGE, no LAGG, no CARP). The daemon IPC design over UNIX sockets is clean but has socket path length risks, a protocol mismatch between docs and code, and no consideration for cross-jail communication. The jail model is sound in theory but the `skilld` jail implementation is a placeholder that won't work as-is.

**Most critical finding**: The project claims to be a "portable datacenter" but has **zero firewall configuration** in the actual kernel config or build scripts. Any network-facing deployment is wide open.

**Issue counts**: 5 critical, 9 major, 11 minor — 25 total.

The ASM agent correctly identified the kernel config issues (COMPAT_LINUX, missing IMAGACT_BINMISC, missing ROOTDEVNAME). I concur with all of those and add the network-specific issues below.

---

## Table of Contents

1. [Network Stack Configuration](#1-network-stack-configuration)
2. [Jail Networking & OpenBSD Analysis](#2-jail-networking--openbsd-analysis)
3. [Daemon IPC Networking](#3-daemon-ipc-networking)
4. [Firewall & Security](#4-firewall--security)
5. [Remote Management](#5-remote-management)
6. [Performance](#6-performance)
7. [Questions for the Cosmo Agent](#7-questions-for-the-cosmo-agent)
8. [Recommendations Summary](#8-recommendations-summary)

---

## 1. Network Stack Configuration

### 1.1 COSMO-BSD-EXAMPLE Kernel Config — Networking Audit

**File**: `config/COSMO-BSD-EXAMPLE`

#### What's Present ✅

| Feature | Config Line | Verdict |
|---------|-------------|---------|
| IPv4 | `options INET` | ✅ Correct |
| IPv6 | `options INET6` | ✅ Correct |
| TCP offload | `options TCP_OFFLOAD` | ✅ Correct |
| SCTP | `options SCTP` | ⚠️ Debatable — see below |
| Loopback | `device loop` | ✅ Correct (but duplicated — see ASM review) |
| Ethernet | `device ether` | ✅ Correct (but duplicated) |
| BPF | `device bpf` | ✅ Correct — essential for tcpdump, DHCP |
| 802.1Q VLAN | `device vlan` | ✅ Correct |
| TUN/TAP | `device tuntap` | ✅ Correct — needed for VPN, jails |
| Intel e1000 | `device em` | ✅ Correct — common in VMs |
| Intel igb | `device igb` | ✅ Correct — common on real hardware |
| Realtek | `device re` | ✅ Correct — common consumer hardware |
| VirtIO net | `device vtnet` | ✅ Correct — essential for KVM/QEMU |

#### What's Missing ❌

### CRITICAL: No Packet Filter (pf) — NE-001

**Severity**: 🔴 CRITICAL

The COSMO-BSD-EXAMPLE kernel config contains **zero firewall support**:
- No `device pf` (PF packet filter)
- No `device pflog` (PF logging)
- No `device pfsync` (PF state sync)
- No `options IPFIREWALL` (ipfw alternative)
- No `options IPFILTER` (ipf alternative)

This is the most glaring omission for a system marketed as a "portable datacenter" and "GovCon ready." A SCIF deployment without a firewall is an immediate non-starter.

The KERNEL.md document correctly includes `device pf`, `device pflog`, `device pfsync` — but the actual config file has none of them. The ASM review noted this as a minor issue; I'm escalating to critical because network security is the foundation of every other security claim.

**Fix**:
```
# --- Packet filter (CRITICAL) ---
device      pf                  # PF packet filter
device      pflog               # PF logging interface
device      pfsync              # PF state synchronization
options     ALTQ                # ALTQ traffic shaping framework
options     ALTQ_CBQ            # Class Based Queuing
options     ALTQ_RED            # Random Early Detection
options     ALTQ_RIO            # RED In/Out
options     ALTQ_HFSC           # Hierarchical Fairness Service Curve
options     ALTQ_PRIQ           # Priority Queuing
options     ALTQ_NOPCC          # Required for SMP
```

### CRITICAL: No VIMAGE (Virtual Network Stacks) — NE-002

**Severity**: 🔴 CRITICAL

The config omits `options VIMAGE`, which provides per-jail network stack virtualization. Without VIMAGE:

- Jails share the host's routing table, ARP table, and network interfaces
- Jails can only use IP-based isolation (aliases on shared interfaces)
- No `epair` virtual Ethernet for jail-to-jail networking
- No per-jail firewall rules (each jail can't run its own pf)
- The entire agentd jail-per-agent architecture described in DAEMON_ARCHITECTURE.md **cannot work properly**

KERNEL.md correctly specifies `options VIMAGE`. The agentd code creates jails named `cosmo-agent-<name>`. Without VIMAGE, these jails have no real network isolation.

**Fix**:
```
options     VIMAGE              # Virtual network stacks (per-jail)
```

### MAJOR: No LAGG (Link Aggregation) — NE-003

**Severity**: 🟠 MAJOR

For a "datacenter" system, link aggregation (802.3ad LACP or failover) is expected. Missing `device lagg` and `device if_lagg`.

On bare metal with dual NICs, LAGG provides:
- Bandwidth aggregation
- NIC failover/redundancy
- 802.3ad LACP for switch-level bonding

**Fix**: Add `device lagg` and `device if_lagg`.

### MAJOR: No CARP (Common Address Redundancy Protocol) — NE-004

**Severity**: 🟠 MAJOR

CARP allows multiple hosts to share an IP address for high availability. For a system that may be deployed in pairs (active/passive), CARP is essential.

**Fix**: Add `device carp`.

### MAJOR: No if_bridge (Network Bridging) — NE-005

**Severity**: 🟠 MAJOR

The config has `device tuntap` for VPN/jail tap devices but no `device if_bridge` to bridge them together. VNET jails with epair interfaces need bridges to reach the external network:

```
Host NIC (em0) ←→ bridge0 ←→ epair0a ←→ [jail: epair0b]
                           ←→ epair1a ←→ [jail: epair1b]
```

Without `if_bridge`, VNET jails can only communicate via routing (slower, more complex).

**Fix**: Add `device if_bridge` and `device epair`.

### MAJOR: Missing miibus (MII Bus) — NE-006

**Severity**: 🟠 MAJOR

(Concurring with ASM review) The `re` (Realtek) driver requires `device miibus` for PHY management. Without it, kernel build fails or Realtek NICs don't link up. `igb` also needs miibus on some variants.

**Fix**: Add `device miibus`.

### MINOR: SCTP May Be Unnecessary — NE-007

**Severity**: 🟡 MINOR

`options SCTP` adds ~200KB to the kernel. SCTP is rarely used in typical deployments. Unless the daemons plan to use SCTP (they don't — they use UNIX sockets and TCP/HTTP), remove it.

**Recommendation**: Remove `options SCTP` from the minimal config. Add to a "full" variant.

### MINOR: Missing Hyper-V Network Driver — NE-008

**Severity**: 🟡 MINOR

For Azure/Hyper-V deployments, the `hn` (Hyper-V network) driver is needed. The config has VirtIO for KVM but no Hyper-V support.

**Fix**: For cloud versatility, add:
```
device      hyperv              # Hyper-V integration
device      hn                  # Hyper-V network
```

### MINOR: Missing VMware vmxnet3 Driver — NE-009

**Severity**: 🟡 MINOR

For VMware ESXi/Workstation deployments, `device vmx` (vmxnet3) provides 10GbE virtual networking with TSO/LRO support, significantly outperforming the emulated e1000.

**Fix**: Add `device vmx`.

### MINOR: No ipfw or ipfw_nat — NE-010

**Severity**: 🟡 MINOR

While pf is the recommended firewall for FreeBSD, some deployments prefer ipfw (especially for jail-level `ipfw` rules with VIMAGE). Having ipfw as an option (compiled as loadable module or in a full config) provides flexibility.

Not strictly needed if pf is properly configured.

---

## 2. Jail Networking & OpenBSD Analysis

### 2.1 Can You Run OpenBSD as a Jail Guest Inside FreeBSD?

**Short answer: No. Absolutely not.**

FreeBSD jails are **OS-level containerization**, not virtualization. Jails share the host kernel. Every process inside a jail makes FreeBSD syscalls to the FreeBSD kernel. OpenBSD has a different kernel, different syscall numbers, different ABI, different everything.

Specifically:
- FreeBSD `SYS_write` = 4; OpenBSD `SYS_write` = 4 (happens to match, but...)
- FreeBSD `SYS_mmap` = 477; OpenBSD `SYS_mmap` = 49 (completely different)
- `struct stat`, `struct sockaddr`, etc. all have different layouts
- OpenBSD's `pledge(2)` and `unveil(2)` are kernel-level — they don't exist in the FreeBSD kernel
- OpenBSD's W^X enforcement is kernel-level
- File system semantics differ (FFS2 vs UFS2, different flags)

**The linuxulator analogy**: FreeBSD has `COMPAT_LINUX` which translates Linux syscalls → FreeBSD syscalls. There is no `COMPAT_OPENBSD`. Nobody has written one. The effort would be enormous and the benefit unclear.

**What can run in a FreeBSD jail**:
- FreeBSD binaries (native)
- Linux binaries (via linuxulator, if compiled in)
- APE/Cosmopolitan binaries (via imgact_binmisc — uses native FreeBSD ABI)

### 2.2 Running OpenBSD Under bhyve on cosmo-bsd

**Yes, this works.** bhyve is FreeBSD's Type-2 hypervisor. OpenBSD is a supported bhyve guest.

**Requirements**:
- `options VMMDEPTH` / `device vmm` in kernel config (currently missing!)
- `kldload vmm` to load the bhyve module
- VT-x/AMD-V hardware support (not available in nested virtualization on some hypervisors)

**Resource overhead**:
| Component | Minimum | Recommended |
|-----------|---------|-------------|
| RAM per OpenBSD VM | 128 MB | 256–512 MB |
| CPU | 1 vCPU | 1–2 vCPUs |
| Disk | N/A (RAM-only) or 1 GB virtio-blk | 2–5 GB |
| Kernel overhead | ~10 MB (vmm module) | Same |

**Networking for bhyve guests**:
- Use `device tap` + `device if_bridge` for bridged networking
- Or `device vmnet` for NAT'd networking
- Each bhyve guest gets a virtio-net interface backed by a tap device

**Implication for cosmo-bsd**: If the "portable datacenter" wants to run OpenBSD VMs (e.g., for an OpenBSD pf firewall in front of FreeBSD services), bhyve is the path. Add to kernel config:
```
device      vmm                 # bhyve hypervisor
```

And add `bhyve`, `bhyveload`, `bhyvectl` to the userland.

### 2.3 VNET Jails — Current State

**Without VIMAGE in the kernel** (current config), jails can only use:
- `ip4.addr = "192.168.1.10/24"` — IP alias on a shared interface
- Jails share the host's routing table, ARP cache, and firewall rules
- All jails see all network traffic (BPF captures show everything)

**With VIMAGE** (recommended), each jail gets:
- Its own network stack (routing table, ARP, firewall)
- An `epair` virtual Ethernet pair (one end in jail, one on host)
- Per-jail pf rules
- Complete isolation — jail A cannot sniff jail B's traffic

**Required kernel options for VNET jails**:
```
options     VIMAGE              # Virtual network stacks
device      epair               # Virtual Ethernet pairs
device      if_bridge           # Network bridging
```

**Required rc.conf and jail.conf**:
```
# /etc/jail.conf example for VNET jail
agent_jail {
    vnet;                          # Enable VNET
    vnet.interface = "epair0b";    # Assign interface
    
    exec.prestart  = "ifconfig epair0 create";
    exec.prestart += "ifconfig epair0a up";
    exec.prestart += "ifconfig bridge0 addm epair0a";
    exec.start     = "ifconfig epair0b 10.0.100.2/24 up";
    exec.start    += "route add default 10.0.100.1";
    exec.poststop  = "ifconfig epair0a destroy";
}
```

### 2.4 Network Isolation Between Agent Jails

The DAEMON_ARCHITECTURE.md describes agent jails communicating via filesystem (agentd routes messages to `/var/agents/<name>/inbox/`). This is good — filesystem IPC avoids network complexity.

However, several concerns:

### CRITICAL: Agent Jails Have No Network Isolation Plan — NE-011

**Severity**: 🔴 CRITICAL

The architecture shows agent jails with network access (skills can call APIs, curl, etc.) but provides **no network isolation strategy**:

- Can jail A access jail B's network services directly?
- Can jail A reach the internet? Can it phone home?
- What prevents a compromised jail from port-scanning the host?
- What prevents a compromised skill from exfiltrating data via DNS/HTTP?

**Required**: A jail network topology document defining:
1. Which jails get external network access (probably only via a proxy)
2. Which jails can communicate with each other (probably none directly)
3. Firewall rules between jail subnets
4. DNS policy per jail

**Recommended topology**:
```
Internet ←→ [pf firewall] ←→ bridge0 (10.0.0.0/24)
                                ├── host:  10.0.0.1
                                ├── llmd:  10.0.0.10 (TCP 8081 only)
                                └── proxy: 10.0.0.11 (HTTP proxy for skills)

Isolated bridge (no default route):
bridge1 (10.0.100.0/24)
  ├── agent-main: 10.0.100.2
  ├── agent-ops:  10.0.100.3
  └── agent-dev:  10.0.100.4

pf rules:
- bridge1 → bridge0: DENY ALL (agents cannot reach services directly)
- bridge1 → internet: DENY ALL (agents cannot reach internet directly)  
- host agentd proxies messages via filesystem (no network needed)
```

### 2.5 APE Binaries Inside Jails — Networking

**Can APE binaries do networking inside FreeBSD jails?**

**Yes.** APE binaries compiled with Cosmopolitan Libc use the native FreeBSD syscall ABI:

| Operation | Syscall | Works in Jail? |
|-----------|---------|----------------|
| `socket(AF_INET, SOCK_STREAM, 0)` | `SYS_socket` (97) | ✅ Yes |
| `socket(AF_INET6, SOCK_STREAM, 0)` | `SYS_socket` (97) | ✅ Yes |
| `socket(AF_UNIX, SOCK_STREAM, 0)` | `SYS_socket` (97) | ✅ Yes |
| `bind()` | `SYS_bind` (104) | ✅ Yes (on jail's IPs) |
| `connect()` | `SYS_connect` (98) | ✅ Yes |
| `listen()` / `accept()` | `SYS_listen` / `SYS_accept` | ✅ Yes |
| `sendto()` / `recvfrom()` | Standard | ✅ Yes |
| Raw sockets (`SOCK_RAW`) | `SYS_socket` | ⚠️ Requires `allow.raw_sockets` |
| `BPF` (`/dev/bpf`) | `ioctl` | ❌ No (unless `allow.bpf`) |
| `kqueue` + `EVFILT_READ` on sockets | `SYS_kqueue` / `SYS_kevent` | ✅ Yes |

**One concern**: Cosmopolitan's `pledge()` is implemented via Linux seccomp on Linux. On FreeBSD, there's no pledge mapping. If any APE binary calls `pledge("stdio rpath inet", NULL)`, it will be a no-op on FreeBSD. This means APE binaries inside jails have **no process-level syscall filtering** — only jail-level restrictions.

**Mitigation**: FreeBSD's Capsicum (`cap_enter()`) could provide similar restrictions, but Cosmopolitan doesn't implement Capsicum wrappers. The jail itself is the security boundary.

### 2.6 The `skilld` Jail Implementation — Analysis

**File**: `src/daemons/skilld/main.c`, lines 175-185

```c
#ifdef __FreeBSD__
        if (skill->jail) {
            execl("/usr/sbin/jail", "jail",
                  "-c", "path=/var/jails/skill",
                  "command", skill->runner,
                  (char *)NULL);
        }
#endif
```

### MAJOR: skilld Jail Execution Is a Non-Functional Placeholder — NE-012

**Severity**: 🟠 MAJOR

The jail invocation has several problems:

1. **Hardcoded jail path** `/var/jails/skill` — not parameterized per skill
2. **No jail name** — `jail -c` requires `name=<name>` to create a named jail
3. **No network config** — no `ip4.addr`, no `vnet`, nothing
4. **No mount setup** — no devfs, no APE loader inside jail
5. **`command` is a jail.conf parameter, not a CLI flag** — the correct syntax is:
   ```
   jail -c name=skill-web-search path=/var/jails/skill \
       ip4.addr=10.0.100.50 command=/path/to/run.sh
   ```
6. **Skill input is passed via environment** (`SKILL_INPUT`), which is fine for small inputs but environment variables have size limits (~128KB on FreeBSD)
7. **No APE loader registration inside jail** — if skills are APE binaries, the jail needs `/usr/bin/ape` and `imgact_binmisc` must be in the host kernel (which it currently isn't)

**Fix**: Rewrite the jail execution to:
```c
#ifdef __FreeBSD__
if (skill->jail) {
    char name_arg[256], path_arg[256], ip_arg[256];
    snprintf(name_arg, sizeof(name_arg), "name=skill-%s", skill->name);
    snprintf(path_arg, sizeof(path_arg), "path=/var/jails/skill-%s", skill->name);
    snprintf(ip_arg, sizeof(ip_arg), "ip4.addr=10.0.200.%d", skill_index + 10);
    
    execl("/usr/sbin/jail", "jail", "-c",
          name_arg, path_arg, ip_arg,
          "mount.devfs",
          "persist",
          "command", skill->runner,
          (char *)NULL);
}
#endif
```

Or better: use pre-configured jail templates in `/etc/jail.conf.d/` and invoke via `jail -c <name>`.

---

## 3. Daemon IPC Networking

### 3.1 UNIX Domain Socket Analysis

All 6 daemons use UNIX domain sockets for IPC. The common `sock.h` header implements:
- Length-prefixed framing (4-byte big-endian header + payload)
- `AF_UNIX` / `SOCK_STREAM` connections
- Path length validation against `sizeof(addr.sun_path)`

### CRITICAL: Protocol Mismatch — Docs Say NDJSON, Code Uses Length-Prefixed Binary — NE-013

**Severity**: 🔴 CRITICAL (integration risk)

The DAEMON_ARCHITECTURE.md shows shell-based interaction:
```sh
echo '{"hook":"analyze","data":"..."}' | nc -U /var/run/hookd.sock
```

But the actual daemon code in `sock.h` uses **length-prefixed binary framing**:
```c
// sock_send_msg: [4-byte length][payload]
// sock_recv_msg: reads [4-byte length][payload]
```

These are **incompatible**. `nc` (netcat) sends raw bytes — no length prefix. Any attempt to use `nc -U /var/run/hookd.sock` as shown in the docs will fail because the daemon will read the first 4 bytes as a length header, get garbage, and either read the wrong number of bytes or error out.

**Options**:
1. **Change code to NDJSON** (newline-delimited JSON) — simpler, debuggable with `nc`, `socat`, `jq`
2. **Keep length-prefixed and fix docs** — add a `cosmobsd-cli` tool that handles framing
3. **Support both** — detect whether first bytes are a length header or `{` and switch modes

**Recommendation**: NDJSON for daemon sockets. Reasons:
- Shell-debuggable (`echo | nc -U` just works)
- Composable with standard tools (`jq`, `grep`, `tee`)
- The TESTING.md test scripts assume `nc -U` works
- Performance difference is negligible for the message volumes involved

The ASM review also noted this issue and recommended NDJSON. I strongly concur.

### 3.2 Socket Path Length Analysis

**FreeBSD `sun_path` limit**: 104 bytes (not 108 — that's Linux)

Current socket paths:

| Daemon | Socket Path | Length | Safe? |
|--------|-------------|--------|-------|
| llmd | `/var/run/llmd.sock` | 19 | ✅ |
| hookd | `/var/run/hookd.sock` | 20 | ✅ |
| skilld | `/var/run/skilld.sock` | 21 | ✅ |
| mcpd | `/var/run/mcpd.sock` | 19 | ✅ |
| reasond | `/var/run/reasond.sock` | 22 | ✅ |
| agentd | `/var/run/agentd.sock` | 21 | ✅ |

All are well within the 104-byte limit.

**But** — the hook response sockets described in DAEMON_ARCHITECTURE.md:
```
/var/run/hookd-responses/syslog-errors.sock
```
This is 46 bytes — still safe.

**Risk scenario**: Agent-specific sockets inside jail paths:
```
/var/agents/cosmo-agent-long-agent-name/inbox/response.sock
```
At 60 bytes, still safe. But if someone creates a deeply nested path:
```
/var/jails/cosmo-agent-my-very-long-descriptive-agent-name/var/run/hookd-responses/long-hook-name.sock
```
That's 101 bytes — dangerously close to 104.

### MINOR: sock.h Uses sizeof(sun_path), Which Is Correct — NE-014

**Severity**: 🟡 MINOR

The code correctly validates:
```c
if (strlen(path) >= sizeof(addr.sun_path)) {
    errno = ENAMETOOLONG;
    return -1;
}
```

`sizeof(addr.sun_path)` evaluates to the platform-correct value at compile time. On FreeBSD, this is 104. On Linux, 108. Cosmopolitan should handle this correctly since it compiles platform-specific code.

**Question for Cosmo agent**: Does Cosmopolitan's `struct sockaddr_un` define `sun_path` as 104 bytes (FreeBSD) or 108 bytes (Linux)? If it uses the Linux size of 108, paths between 104-108 bytes would compile fine but fail at runtime on FreeBSD with `EINVAL` from `bind()`.

### 3.3 Socket Permissions in Jails

The `sock.h` code sets socket permissions to `0660`:
```c
chmod(path, 0660);
```

### MAJOR: Socket File Permissions Need Uid/Gid Strategy — NE-015

**Severity**: 🟠 MAJOR

With mode `0660`, only the owner and group can access the socket. But:

1. **Which user owns the socket?** All daemons run as root (they `fork()` and `exec()` with no privilege drop). This means all sockets are `root:wheel 0660`.
2. **Can jailed processes connect to host sockets?** No — jails cannot see the host's `/var/run/`. This is correct.
3. **Cross-daemon communication**: If all daemons run as root, `0660` is fine. But best practice is to run each daemon as a separate user and use a shared group (e.g., `cosmobsd`).

**Recommendation**: 
- Create a `_cosmobsd` group
- Run each daemon as a dedicated user (`_llmd`, `_hookd`, etc.) in group `_cosmobsd`
- Socket mode `0660` then allows cross-daemon communication via group
- Add `daemon_user` config option to each daemon

### 3.4 Cross-Jail Communication Patterns

The architecture uses two IPC mechanisms:

1. **UNIX domain sockets** (daemons ↔ daemons): All on the host side
2. **Filesystem mailboxes** (agentd → agent jails): Via `/var/agents/<name>/inbox/`

### MAJOR: Cross-Jail Socket Access Is Impossible — NE-016

**Severity**: 🟠 MAJOR

A process inside a jail **cannot** connect to a UNIX domain socket on the host (e.g., `/var/run/llmd.sock`). The jail's filesystem root is isolated — `/var/run/llmd.sock` inside the jail doesn't exist unless explicitly mounted.

**Implications**:
- Agent jails cannot directly call llmd, hookd, or any daemon
- Skills running in jails cannot directly report results via sockets
- The only cross-boundary mechanism is the filesystem (nullfs mounts)

**This is actually correct for the current architecture** — agentd acts as the host-side postal service, and skills report via stdout (piped back to skilld on the host). But it should be **explicitly documented** that:
- All 6 daemons run on the **host** (not in jails)
- Jails only run agent processes and skill scripts
- Communication from jail → host is via filesystem (not sockets)

**Alternative**: For jails that need socket access to host daemons, use nullfs to expose specific sockets:
```sh
mount -t nullfs /var/run/llmd.sock /jail/agent/var/run/llmd.sock
```
But this weakens isolation. The filesystem approach is better.

### 3.5 Should Any Daemons Use TCP/IP Instead of UNIX Sockets?

**Current**: All daemons use UNIX domain sockets. llmd also exposes TCP port 8081 (for the OpenAI-compatible HTTP API).

**Analysis**:

| Scenario | UNIX Socket | TCP/IP | Recommendation |
|----------|-------------|--------|----------------|
| Single-host deployment | ✅ Faster, more secure | ❌ Unnecessary overhead | UNIX socket |
| Multi-host distributed | ❌ Local only | ✅ Required | TCP/IP |
| Jail ↔ Host | ❌ Can't cross jail boundary | ✅ Works via loopback | Filesystem or nullfs |
| Monitoring/debugging | ❌ Needs local access | ✅ Remote access | TCP (optional) |

**Recommendation for distributed scenarios**:

If cosmo-bsd ever needs to scale across multiple hosts, these daemons should add TCP listeners:
- **llmd**: Already has TCP 8081 ✅
- **agentd**: Would benefit from TCP for cross-host agent messaging
- **hookd**: Would benefit from TCP for distributed event routing

All others (mcpd, reasond, skilld) are tightly coupled to local llmd and should stay UNIX-only.

**For now**: UNIX sockets are the right choice for a single-host RAM-only system. The design is sound.

### 3.6 All Daemons Are Single-Threaded — Potential Bottleneck

### MAJOR: Single-Threaded Event Loop Blocks on LLM Inference — NE-017

**Severity**: 🟠 MAJOR

Every daemon uses a single-threaded accept loop:
```c
while (!got_sigterm) {
    int client_fd = sock_accept(listen_fd, 1);  // 1-second timeout
    if (client_fd < 0) continue;
    handle_client(client_fd);  // BLOCKS until complete
}
```

When `hookd` forwards a request to `llmd`, it blocks waiting for the LLM response (which can take 5-30 seconds). During this time, **no other hooks can be processed**. Similarly, `reasond` makes 3-12 LLM calls per task (plan + implement + verify × iterations) — blocking for potentially minutes.

**Impact**:
- hookd: A slow hook blocks all other hooks
- mcpd: A tool-call loop blocks all other requests
- reasond: A reasoning task blocks everything for minutes
- Health checks fail when the daemon is blocked on an LLM call

**Fix options**:
1. **fork() per request** — simple, UNIX-y, each request gets its own process
2. **Non-blocking I/O + kqueue** — event-driven, more efficient
3. **Thread pool** — `pthread_create` per request (Cosmopolitan supports pthreads)

**Recommendation**: `fork()` per client connection. It's the simplest change:
```c
client_fd = sock_accept(listen_fd, 1);
if (client_fd < 0) continue;

pid_t child = fork();
if (child == 0) {
    close(listen_fd);
    handle_client(client_fd);
    _exit(0);
} else {
    close(client_fd);
    waitpid(-1, NULL, WNOHANG);  // reap zombies
}
```

---

## 4. Firewall & Security

### 4.1 PF Configuration

**Status**: Not configured. Not even compiled into the kernel.

### CRITICAL: No Default Firewall Configuration — NE-018

**Severity**: 🔴 CRITICAL

There is no `/etc/pf.conf` in the ramdisk build (`build-ramdisk.sh`), no `pf_enable="YES"` in `/etc/rc.conf`, and no kernel support.

**Required pf.conf for cosmo-bsd**:

```
# /etc/pf.conf — cosmo-bsd default firewall
# ============================================

# Macros
ext_if = "vtnet0"          # Primary interface (auto-detect in rc.conf)
jail_net = "10.0.100.0/24" # Agent jail network
svc_net = "10.0.0.0/24"    # Service network

# Tables
table <bruteforce> persist

# Options
set skip on lo0
set block-policy drop
set loginterface $ext_if

# Scrub
scrub in all

# NAT for jails (if jails need internet access)
nat on $ext_if from $jail_net to any -> ($ext_if)

# Default deny
block in log all
block out log all

# Allow loopback
pass quick on lo0

# Allow established connections
pass out quick on $ext_if keep state

# Allow ICMP (essential for path MTU discovery)
pass in quick on $ext_if proto icmp icmp-type { echoreq, unreach, timex }
pass in quick on $ext_if proto icmp6

# Allow SSH (rate-limited)
pass in quick on $ext_if proto tcp to port 22 \
    flags S/SA keep state \
    (max-src-conn 10, max-src-conn-rate 5/60, \
     overload <bruteforce> flush global)

# Allow HTTP (redbean, if exposed)
# pass in quick on $ext_if proto tcp to port { 8080 8443 } keep state

# Block bruteforce attackers
block in quick from <bruteforce>

# Inter-jail rules
# Agent jails cannot reach each other directly
block quick on bridge1 from $jail_net to $jail_net

# Agent jails cannot reach host services
block quick from $jail_net to $svc_net
```

**Add to build-ramdisk.sh**: Include this as `/etc/pf.conf` and add `pf_enable="YES"` to rc.conf.

### 4.2 VIMAGE Network Namespace Isolation

Without VIMAGE (current state), all jails share:
- The host's routing table
- The host's ARP cache
- The host's firewall rules (pf applies globally, not per-jail)
- BPF access (if allowed — any jail could sniff all traffic)

With VIMAGE:
- Each jail gets its own network stack
- Per-jail pf rules (load pf inside the jail)
- Independent routing tables
- Network traffic is isolated at the kernel level

**This is essential for the "portable datacenter" claim.** Without per-jail network isolation, it's a portable server at best.

### 4.3 "Portable Datacenter" Network Security Concerns

The README claims: "One file. Any hardware. Full datacenter." From a network security perspective:

| Claim | Reality | Gap |
|-------|---------|-----|
| Air-gap native | ✅ Runs from RAM, no disk | ✅ No gap |
| FIPS-capable | ⚠️ FreeBSD has FIPS modules | Need `device aesni` + crypto config |
| GovCon ready (SCIF) | ❌ No firewall, no hardening | 🔴 Critical gap |
| Walk into SCIF with USB | ⚠️ SCIF has no network | Lower risk if truly air-gapped |
| No supply chain | ✅ Single binary, auditable | ✅ Good |

**For a true datacenter claim, need**:
1. Default-deny firewall ✅ (add pf)
2. Per-service network isolation ✅ (add VIMAGE + pf per jail)
3. Encrypted communications (TLS for any exposed service)
4. Audit logging (pf logging, system audit)
5. Time synchronization (NTP — but air-gapped systems use GPS or manual)

### 4.4 rc.conf Network Security Hardening

**File**: `scripts/build-ramdisk.sh` — generated `/etc/rc.conf`

Current:
```sh
ifconfig_DEFAULT="DHCP"
```

**Issues**:
- DHCP on "first interface" is fine for testing but a security risk in production — DHCP servers can inject routes, DNS servers, NTP servers
- No `sshd_enable` in rc.conf but serial console gives root shell without auth (noted by ASM review)

**Recommended additions to rc.conf**:
```sh
# Security
pf_enable="YES"
pf_rules="/etc/pf.conf"
pflog_enable="YES"
syslogd_flags="-ss"          # No remote syslog (security)
tcp_drop_synfin="YES"        # Drop SYN+FIN packets
icmp_drop_redirect="YES"     # Ignore ICMP redirects
clear_tmp_enable="YES"       # Clear /tmp at boot
```

**Recommended sysctl.conf additions**:
```sh
# Network security hardening
net.inet.tcp.blackhole=2        # Drop TCP to closed ports (no RST)
net.inet.udp.blackhole=1        # Drop UDP to closed ports (no ICMP)
net.inet.icmp.drop_redirect=1   # Ignore ICMP redirects
net.inet.tcp.drop_synfin=1      # Drop SYN+FIN
net.inet.ip.redirect=0          # Don't send ICMP redirects
net.inet.ip.random_id=1         # Randomize IP ID
net.inet6.ip6.redirect=0        # No IPv6 redirects
security.bsd.see_other_uids=0   # Hide processes from other users
security.bsd.see_other_gids=0   # Hide processes from other groups
security.bsd.unprivileged_read_msgbuf=0  # No dmesg for unprivileged
```

---

## 5. Remote Management

### 5.1 SSH Configuration

**Status**: OpenSSH is available via superconfigure (APE build). The rc.conf sets `sshd_enable="NO"` by default.

### MINOR: No SSH Host Key Generation — NE-019

**Severity**: 🟡 MINOR

Since the system boots from RAM, SSH host keys must be generated on every boot. There's no rc.d script for this. Without pre-generated host keys, sshd won't start.

**Fix**: Add to the boot scripts:
```sh
# Generate SSH host keys if missing (RAM-only system)
if [ ! -f /etc/ssh/ssh_host_ed25519_key ]; then
    ssh-keygen -t ed25519 -f /etc/ssh/ssh_host_ed25519_key -N "" -q
    ssh-keygen -t rsa -b 4096 -f /etc/ssh/ssh_host_rsa_key -N "" -q
fi
```

**Security note**: Since keys are regenerated every boot, SSH clients will get host key mismatch warnings. For persistent deployments, inject keys via the overlay directory or a configuration USB.

### 5.2 Serial Console Configuration

**Current state**: The COSMO-BSD-EXAMPLE has `options CONSPEED=115200` and `device uart`, which is correct. The build-image.sh loader.conf has `boot_serial` commented out.

### MINOR: Serial Console Not Fully Configured — NE-020

**Severity**: 🟡 MINOR

For headless operation (the primary use case for a datacenter/SCIF deployment), serial console needs to be the primary console. The loader.conf should include:

```
comconsole_speed="115200"
console="comconsole,vidconsole"
boot_serial="YES"
boot_multicons="YES"
```

Currently, the `/etc/ttys` runs `/bin/sh` on `ttyu0` (serial), which is correct for giving a serial shell. But there's no baud rate set in ttys (should specify `std.115200`).

### 5.3 Out-of-Band Management

For bare-metal deployments, IPMI/BMC/iLO management is handled by hardware, not the OS. But cosmo-bsd should consider:

1. **Serial-over-LAN (SOL)**: Works with the current serial console config
2. **IPMI `device ipmi`**: Add to kernel config for hardware health monitoring
3. **Watchdog timer**: Add `device ichwd` or similar for automatic reboot on hang

### MINOR: No Hardware Watchdog — NE-021

**Severity**: 🟡 MINOR

For unattended datacenter operation, a hardware watchdog prevents permanent hangs.

**Fix**: Add to kernel config:
```
device      ichwd               # Intel ICH watchdog timer
```

And in rc.conf:
```
watchdogd_enable="YES"
```

### 5.4 Deploying via Depenguinator / depenguin.me

The DEPENGUINATOR.md correctly describes the flow:

1. Boot into existing Linux rescue environment
2. Download/upload cosmo-bsd image
3. Write to swap partition or spare disk
4. Update bootloader
5. Reboot into FreeBSD

**Network requirements for depenguinator-style deployment**:
- Working network on the rescue Linux (to download the image or SCP it)
- SSH access to the rescue environment
- Correct network config for FreeBSD post-reboot (IP, gateway, DNS)

### MAJOR: No Post-Depenguinator Network Config Mechanism — NE-022

**Severity**: 🟠 MAJOR

After a depenguinator-style replacement, the FreeBSD system boots with `ifconfig_DEFAULT="DHCP"`. This works if:
- There's a DHCP server on the network
- The NIC driver matches (vtnet for VM, em/igb for bare metal)

But if the target system uses a static IP (common in datacenters), there's no mechanism to inject the network config before the replacement. The depenguinator v2 solved this by generating the mfsBSD image with the target network config baked in.

**Fix**: The `cosmo-bsd.com --replace` launcher should accept network config:
```sh
cosmo-bsd.com --replace \
    --ip 10.0.1.50/24 \
    --gateway 10.0.1.1 \
    --dns 10.0.1.1 \
    --hostname cosmo-dc1
```

These values should be written into the ramdisk's rc.conf before reboot.

---

## 6. Performance

### 6.1 Network Driver Choices for Common Hypervisors

| Hypervisor | Best Driver | Config Present? | Notes |
|------------|-------------|-----------------|-------|
| KVM/QEMU | `vtnet` (virtio-net) | ✅ Yes | Best choice — paravirtualized |
| VMware ESXi | `vmx` (vmxnet3) | ❌ No | 10GbE, TSO/LRO — add `device vmx` |
| VirtualBox | `em` (e1000) | ✅ Yes | VBox defaults to e1000 |
| Hyper-V | `hn` (hv_netvsc) | ❌ No | Azure/Hyper-V — add `device hn` |
| Xen | `xn` (netfront) | ❌ No | AWS/Xen — add `device xn` |
| Bare metal Intel | `em`/`igb`/`ix` | ✅ Partial | ix (10GbE) in KERNEL.md but not in config |
| Bare metal Realtek | `re` | ✅ Yes | Needs `miibus` |
| Bare metal Broadcom | — | ❌ No | May need `bge` or `bnxt` |

### MINOR: Missing Cloud/Hypervisor Drivers — NE-023

**Severity**: 🟡 MINOR

For cloud deployments (AWS, Azure, GCP), missing drivers means the system can't boot:
- AWS: Needs `xn` (Xen) or `ena` (Elastic Network Adapter) for modern instances
- Azure: Needs `hn` (Hyper-V)
- GCP: Uses VirtIO (covered by `vtnet`)

**Recommendation**: Create a `COSMO-BSD-CLOUD` kernel config with all hypervisor drivers, or load them as modules.

### 6.2 Jumbo Frames and Offloading

The kernel config has `options TCP_OFFLOAD` which enables the TCP offload framework. But actual TSO/LRO depends on driver support:

| Feature | vtnet | em | igb | ix |
|---------|-------|-----|-----|-----|
| TSO (TCP Segmentation Offload) | ✅ | ✅ | ✅ | ✅ |
| LRO (Large Receive Offload) | ✅ | ⚠️ | ✅ | ✅ |
| Checksum offload | ✅ | ✅ | ✅ | ✅ |
| Jumbo frames (MTU 9000) | ✅ | ✅ | ✅ | ✅ |

**Jumbo frames**: Not configured by default (MTU 1500). For internal datacenter networks, MTU 9000 reduces CPU overhead significantly. Add sysctl:
```
net.link.ifqmaxlen=1024     # Increase interface queue length
```

And in rc.conf for specific interfaces:
```
ifconfig_igb0="inet 10.0.0.1/24 mtu 9000"
```

### 6.3 Network sysctl Tunables

The docs mention some tunables. Here's a recommended baseline for cosmo-bsd:

```sh
# /etc/sysctl.conf — Network performance

# TCP performance
net.inet.tcp.sendspace=262144        # TCP send buffer (256KB)
net.inet.tcp.recvspace=262144        # TCP receive buffer (256KB)
net.inet.tcp.sendbuf_max=16777216    # Max send buffer (16MB)
net.inet.tcp.recvbuf_max=16777216    # Max recv buffer (16MB)
net.inet.tcp.sendbuf_auto=1          # Auto-tune send buffer
net.inet.tcp.recvbuf_auto=1          # Auto-tune recv buffer
net.inet.tcp.sendbuf_inc=16384       # Auto-tune increment
net.inet.tcp.mssdflt=1460            # Default MSS
net.inet.tcp.minmss=216              # Minimum MSS
net.inet.tcp.rfc1323=1               # TCP timestamps + window scaling
net.inet.tcp.rfc3390=1               # Increased initial window
net.inet.tcp.nolocaltimewait=1       # Skip TIME_WAIT for loopback
net.inet.tcp.fast_finwait2_recycle=1 # Faster FIN-WAIT-2 cleanup
net.inet.tcp.finwait2_timeout=5000   # 5s FIN-WAIT-2 timeout

# Socket buffer limits
kern.ipc.maxsockbuf=16777216         # Max socket buffer (16MB)
kern.ipc.somaxconn=1024              # Listen backlog

# Network interface
net.link.ifqmaxlen=1024              # Interface queue length

# Reduce memory pressure for RAM-only system
net.inet.tcp.hostcache.cachelimit=512
net.inet.tcp.hostcache.timeout=3600
```

### MINOR: The `hw.physmem` Limit in loader.conf — NE-024

**Severity**: 🟡 MINOR (concurring with ASM review)

The `hw.physmem="1073741824"` (1GB) limit in build-image.sh is catastrophic for networking performance. Network buffers (mbufs) are allocated from kernel memory. With 1GB physical memory on a 4GB machine:
- mbuf allocation fails under load
- TCP connections drop
- llamafile can't mmap models

**Fix**: Remove `hw.physmem` entirely. Already noted by ASM review — I'm adding the networking-specific impact.

### 6.4 mbuf Tuning for RAM-Only Systems

FreeBSD's mbuf system allocates network buffers from kernel memory. For a RAM-only system, ensure adequate mbuf allocation:

```sh
# loader.conf
kern.ipc.nmbclusters=32768          # Number of mbuf clusters
kern.ipc.nmbjumbop=4096             # Number of page-sized jumbo mbufs
kern.ipc.nmbjumbo9=2048             # Number of 9KB jumbo mbufs (jumbo frames)
```

### MINOR: No kern.racct.enable in loader.conf — NE-025

**Severity**: 🟡 MINOR (concurring with ASM review)

RCTL (resource accounting) is needed for jail resource limits. Without `kern.racct.enable=1` in loader.conf, the `rctl` commands in the jail configuration fail silently.

**Fix**: Add to generated loader.conf:
```
kern.racct.enable=1
```

---

## 7. Questions for the Cosmo Agent

These require Cosmopolitan Libc expertise:

1. **`sockaddr_un.sun_path` size on FreeBSD**: Does Cosmopolitan compile with 104 bytes (FreeBSD native) or 108 bytes (Linux)? If 108, socket paths 105-108 chars will cause `EINVAL` on FreeBSD `bind()`.

2. **`kqueue`/`kevent` struct layout**: The `struct kevent` differs between FreeBSD (`uintptr_t ident`, `short filter`, `u_short flags`) and macOS (`uintptr_t ident`, `int16_t filter`, `uint16_t flags`). Does Cosmopolitan handle this transparently in its kqueue wrapper?

3. **`pledge()`/`unveil()` on FreeBSD**: These are no-ops on FreeBSD per USERLAND.md. Is there any plan to map them to Capsicum (`cap_enter()`, `cap_rights_limit()`)? This matters for the security model of skills running inside jails.

4. **`fork()` + `exec()` in APE binaries**: When an APE daemon (e.g., skilld) `fork()`s and `execl()`s a skill script, does the child process inherit the APE execution context correctly? Or does the `exec()`d binary need to go through the APE loader again (which it should, if `imgact_binmisc` is registered)?

5. **Network socket options**: Does Cosmopolitan support `setsockopt(SO_REUSEADDR)`, `SO_REUSEPORT`, `SO_KEEPALIVE` on FreeBSD? These are important for daemon reliability.

6. **`recvmsg()`/`sendmsg()` with `SCM_RIGHTS`**: Can Cosmopolitan pass file descriptors between processes via UNIX sockets on FreeBSD? This would enable a more elegant IPC pattern for skilld → mcpd communication.

---

## 8. Recommendations Summary

### Priority 1 — Critical (Must Fix Before Any Network-Facing Deployment)

| ID | Issue | Fix |
|----|-------|-----|
| NE-001 | No packet filter in kernel | Add `device pf`, `pflog`, ALTQ options |
| NE-002 | No VIMAGE for jail networking | Add `options VIMAGE` |
| NE-011 | No jail network isolation plan | Design and document network topology |
| NE-013 | Protocol mismatch (docs vs code) | Switch to NDJSON or document framing |
| NE-018 | No default firewall config | Create `/etc/pf.conf`, enable in rc.conf |

### Priority 2 — Major (Must Fix Before Production)

| ID | Issue | Fix |
|----|-------|-----|
| NE-003 | No LAGG | Add `device lagg` |
| NE-004 | No CARP | Add `device carp` |
| NE-005 | No if_bridge/epair | Add `device if_bridge`, `device epair` |
| NE-006 | Missing miibus | Add `device miibus` |
| NE-012 | skilld jail exec broken | Rewrite jail invocation |
| NE-015 | No daemon uid/gid strategy | Add per-daemon users + shared group |
| NE-016 | Cross-jail socket access undocumented | Document host-only daemon model |
| NE-017 | Single-threaded blocking | Add fork() per client |
| NE-022 | No post-depenguinator network config | Add --ip/--gateway flags to launcher |

### Priority 3 — Minor (Nice to Have)

| ID | Issue | Fix |
|----|-------|-----|
| NE-007 | SCTP unnecessary | Remove from minimal config |
| NE-008 | No Hyper-V driver | Add `device hn` |
| NE-009 | No vmxnet3 driver | Add `device vmx` |
| NE-010 | No ipfw alternative | Document pf as primary |
| NE-014 | Socket path validation correct | Document 104-byte limit |
| NE-019 | No SSH host key gen | Add to boot scripts |
| NE-020 | Serial console incomplete | Add console directives to loader.conf |
| NE-021 | No hardware watchdog | Add `device ichwd` |
| NE-023 | Missing cloud drivers | Create COSMO-BSD-CLOUD config |
| NE-024 | hw.physmem limits RAM | Remove from loader.conf |
| NE-025 | No kern.racct.enable | Add to loader.conf |

### Corrected Kernel Config — Networking Section

```diff
  # --- Networking ---
  device      loop
  device      ether
  device      bpf
  device      vlan
  device      tuntap
+ device      epair               # Virtual Ethernet pairs (for VNET jails)
+ device      if_bridge           # Network bridging
+ device      lagg                # Link aggregation (802.3ad LACP)
+ device      carp                # Common Address Redundancy Protocol
  device      em
  device      igb
  device      re
+ device      miibus              # MII bus (required by re, igb)
+ device      vmx                 # VMware vmxnet3
  device      vtnet               # VirtIO (QEMU/KVM)

+ # --- Packet filter ---
+ device      pf                  # PF packet filter
+ device      pflog               # PF logging
+ device      pfsync              # PF state sync (HA)
+ options     ALTQ                # ALTQ traffic shaping
+ options     ALTQ_CBQ
+ options     ALTQ_HFSC
+ options     ALTQ_PRIQ
+ options     ALTQ_NOPCC          # Required for SMP

+ # --- Jail networking ---
+ options     VIMAGE              # Virtual network stacks (per-jail)

- options     SCTP                # Remove from minimal config
```

---

## Appendix A: OpenBSD-in-Jail Feasibility Matrix

| Approach | Feasibility | Network Impact | Notes |
|----------|-------------|----------------|-------|
| OpenBSD in FreeBSD jail | ❌ Impossible | N/A | Different kernel ABI |
| OpenBSD under bhyve | ✅ Viable | TAP + bridge | Needs `device vmm`, VT-x |
| OpenBSD under QEMU | ✅ Viable (slow) | TAP or user-mode | Emulated, no VT-x needed |
| FreeBSD jail w/ OpenBSD tools | ✅ Viable | Normal jail networking | Port OpenBSD tools to APE |
| Run Cosmopolitan on OpenBSD | ✅ Works natively | OpenBSD network stack | APE supports OpenBSD |

**Best path**: If OpenBSD's pf is desired, run it under bhyve as a network firewall VM in front of FreeBSD jails. This gives:
- OpenBSD's pf (latest version, all features)
- FreeBSD's jails for application isolation
- bhyve's hardware acceleration for near-native performance
- TAP bridge between OpenBSD VM and FreeBSD host

## Appendix B: Recommended Network Architecture Diagram

```
┌─────────────────────────────────────────────────────────────┐
│                    cosmo-bsd Host                           │
│                                                             │
│  Physical NIC (em0/vtnet0)                                  │
│       │                                                     │
│  ┌────▼────┐                                                │
│  │   pf    │  ← Default deny, rate limiting, scrub          │
│  └────┬────┘                                                │
│       │                                                     │
│  ┌────▼──────────────────────────────────────┐              │
│  │  bridge0 (Service Network: 10.0.0.0/24)   │              │
│  │   │                                        │              │
│  │   ├── host: 10.0.0.1                      │              │
│  │   ├── llmd:  localhost:8081 (TCP)          │              │
│  │   └── sshd:  0.0.0.0:22                   │              │
│  └────────────────────────────────────────────┘              │
│                                                             │
│  Host-side daemons (UNIX sockets only, no network):         │
│  ┌──────────────────────────────────────────┐               │
│  │ hookd  ←→ /var/run/hookd.sock            │               │
│  │ mcpd   ←→ /var/run/mcpd.sock             │               │
│  │ skilld ←→ /var/run/skilld.sock            │               │
│  │ reasond←→ /var/run/reasond.sock           │               │
│  │ agentd ←→ /var/run/agentd.sock            │               │
│  └──────────────────────────────────────────┘               │
│                                                             │
│  ┌────────────────────────────────────────────┐             │
│  │  bridge1 (Isolated Agent Net: 10.0.100.0/24)│            │
│  │  (no default route — fully isolated)       │             │
│  │   │                                        │             │
│  │   ├── VNET jail: agent-main  10.0.100.2    │             │
│  │   ├── VNET jail: agent-ops   10.0.100.3    │             │
│  │   └── VNET jail: agent-dev   10.0.100.4    │             │
│  └────────────────────────────────────────────┘             │
│                                                             │
│  Communication flow:                                        │
│  Agent jails ←filesystem→ agentd ←socket→ hookd/mcpd/llmd  │
│  Skills ←pipe→ skilld (host) ←socket→ mcpd ←socket→ llmd   │
└─────────────────────────────────────────────────────────────┘
```

---

*Review complete. 5 critical, 9 major, 11 minor issues identified. The daemon IPC design is architecturally sound but needs protocol alignment and concurrency. The network stack needs significant additions before any production or security-sensitive deployment.*
