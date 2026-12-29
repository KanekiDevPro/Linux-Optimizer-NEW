# Linux-Optimizer

A robust, idempotent system optimizer for **Ubuntu** servers — built for both high-performance VPN/proxy/relay workloads and general web/app/database servers. Ships as two scripts: a hardened **launcher** (hosts + DNS + timezone + verified Stage 2 runner) and the **Ubuntu optimizer** (`scripts/ubuntu-optimizer.sh`, `v2.1.0`) for updates, packages, swap, sysctl, SSH, and system limits.

> **Scope note:** Active `v2.1.0` development and hardening target **Ubuntu 20.04+** (and Debian-compatible derivatives for Stage 2). The scripts for `debian`, `fedora`, and `centos` under `scripts/` are legacy scripts and are not yet upgraded to `v2.1.0`.
>
> **Note:** This tool does **not** create tunnels. It prepares the server for high-performance VPN/proxy workloads (WireGuard, OpenVPN, Xray, etc.) or general server hosting by tuning kernel parameters and system settings.

---

## What it does

**Stage 1 — Launcher (`linux-optimizer.sh`, rev. 4)**
- Fixes `/etc/hosts` (`127.0.1.1 <hostname>`) with newline-safe append and one-time `/etc/hosts.bak`
- Configures DNS from 15 presets (Cloudflare, Google, Quad9, AdGuard, OpenDNS, Iranian resolvers, custom IPv4/IPv6-only with `--dns-dot`) and per-server DoT (SNI) on systemd ≥ 243
- Supports `systemd-resolved`, NetworkManager (skipping virtual interfaces), `resolvconf`, or direct `/etc/resolv.conf` — auto-detected
- Writes atomic config files, preserves DoT `#SNI` across DHCP renewals (`dns.env` + `networkd-dispatcher` hook), and writes a netplan override (matching `dhcp4-overrides`/`dhcp6-overrides` when dual-stack DHCP is enabled)
- Validates DNS replies against censorship sinkhole/bogon IPs (e.g., `10.10.34.*`), verifies the effective resolver adopted a requested server, and optionally checks TCP/853 reachability (informational only in opportunistic DoT mode)
- Auto-detects the timezone from your public IP (HTTPS-first lookup with HTTP fallback and per-country fallback)
- Checks local `./optimizer.sh`, `./${OS}-optimizer.sh`, and `./scripts/${OS}-optimizer.sh` (root-owned, non-world-writable) before downloading
- Verifies Stage 2 checksums case-insensitively via explicit SHA-256 env vars or GitHub Release `SHA256SUMS` (when `--optimizer-ref=vX.Y.Z`)
- Forwards Stage 2 flags (`--profile`, `--swap-size`, `--ssh-forwarding`, `--dry-run`, `--rollback`, `--remove-swap`, `--yes`, `--reboot`/`--no-reboot`) safely

**Stage 2 — Ubuntu optimizer (`scripts/ubuntu-optimizer.sh`, `v2.1.0`)**
- System update + cleanup (`apt-get -y full-upgrade`, `autoremove --purge`, `clean`) and minimal useful packages (single `apt` transaction with per-package fallback)
- Filesystem-aware, transactional swap file creation with free-space checks on both create and resize
- Profile-based sysctl tuning (`balanced | general-server | vpn-high-throughput | vpn-low-latency | conservative | auto`), BBR + `fq`/`fq_codel` when available
- SSH hardening via managed drop-in (`/etc/ssh/sshd_config.d/00-optimizer.conf`), verified with `sshd -t` and `sshd -T`, safe `reload` (never restarts), and Ubuntu 24.04 `ssh.socket` awareness
- Finite, DoS-resistant limits in `/etc/security/limits.d/99-optimizer.conf`, RAM-aware `memlock`, and systemd drop-ins (`/etc/systemd/{system,user}.conf.d/99-optimizer.conf` using `DefaultLimitNOFILE=1024:1048576` to protect legacy `select()` apps while allowing services up to `1048576`)
- Full `--dry-run` preview and `--rollback` (uninstall managed drop-ins/settings; `/swapfile` only removed with explicit `--remove-swap` or interactive confirmation)

---

## Key features & deliberate choices

- **Idempotent & atomic** — managed files are staged and atomically replaced with `mv -f`; trailing newlines are checked before any append.
- **Honest status & no surprise reboots** — failed stages are tracked and printed; `-y`/`--yes` **never** reboots automatically unless you explicitly pass `--reboot`.
- **Forwarding safety** — `general-server` and `conservative` leave `ip_forward` untouched (safer for web/app/DB hosts and Docker). VPN profiles enable IPv4/IPv6 forwarding and automatically add `net.ipv6.conf.<iface>.accept_ra = 2` when the default IPv6 route uses RA/SLAAC.
- **Deliberate sysctl/SSH defaults:** no `tcp_tw_reuse`, ephemeral ports start at `10000`, no pinned SSH `Ciphers` list, `kernel.panic = 10`, and `AllowTcpForwarding yes` by default (override with `--ssh-forwarding=no` if you do not need SSH tunneling).
- **Backup rotation & signal safety** — timestamped backups (last 5 kept), `INT`/`TERM` traps, and FD 9 (`flock`) closed when calling external services so background daemons cannot pin the lock file.
- **Iran / restricted networks** — IR presets automatically disable strict `DNSSEC` (`DNSSEC=no`), use neutral probe domains, reject `10.10.34.*` sinkhole responses, and treat unreachable TCP/853 as a warning rather than a hard failure under opportunistic DoT.

> [!WARNING]
> **Before running on production servers:**
> - `--update` / `--all` runs `apt-get -y autoremove --purge`. Review or run selective flags (`--network --ssh --limits`) if you hold custom/manual packages.
> - On netplan hosts, if an earlier YAML file (such as `50-cloud-init.yaml`) defines static `nameservers.addresses`, netplan **merges** lists instead of replacing them; the launcher will warn you when it detects this.
> - Always test changes with `--dry-run` first and keep a console session open.

---

## Installation & Verified Usage

### Interactive (recommended first run)

```bash
wget https://raw.githubusercontent.com/KanekiDevPro/Linux-Optimizer-NEW/main/linux-optimizer.sh -O linux-optimizer.sh
chmod +x linux-optimizer.sh
sudo ./linux-optimizer.sh --dry-run --dns=2 --profile=auto
sudo ./linux-optimizer.sh
```

### Pinned release (verified via `SHA256SUMS`)

When `--optimizer-ref` points to a release tag (`vX.Y.Z`), the launcher automatically fetches and verifies `SHA256SUMS` from that GitHub Release:

```bash
curl -fsSLO https://github.com/KanekiDevPro/Linux-Optimizer-NEW/releases/download/v2.1.0/linux-optimizer.sh
sudo bash linux-optimizer.sh --dns=2 --profile=general-server --optimizer-ref=v2.1.0 --pin-checksum --yes
```

You can also pin an explicit SHA-256 hash directly:

```bash
OPT_OPTIMIZER_SHA256_UBUNTU="<sha256>" \
  sudo -E bash linux-optimizer.sh --dns=2 --profile=auto --optimizer-ref=v2.1.0 --yes
```

### Non-interactive from `main` (unpinned)

Non-interactive `--yes` refuses to execute an unverified remote optimizer script unless you either use a pinned checksum / release tag or explicitly pass `--allow-unverified`:

```bash
# Cloudflare Anti-Malware DNS + full Ubuntu optimization (no auto-reboot)
sudo bash linux-optimizer.sh --dns=2 --profile=auto --yes --allow-unverified

# Custom DNS with non-interactive DoT SNI hostnames
sudo bash linux-optimizer.sh --dns=15 \
  --dns-v4="1.1.1.1 8.8.8.8" \
  --dns-dot="one.one.one.one dns.google" \
  --profile=general-server --yes --allow-unverified

# Custom IPv6-only DNS + fixed timezone, launcher only
sudo bash linux-optimizer.sh --dns=15 \
  --dns-v6="2606:4700:4700::1111 2001:4860:4860::8888" \
  --timezone=Asia/Tehran --no-optimizer --yes

# Preview everything without modifying the system
sudo bash linux-optimizer.sh --dry-run --dns=2 --profile=general-server --swap-size=4G

# Rollback managed DNS and Stage 2 changes (keeps /swapfile unless --remove-swap)
sudo bash linux-optimizer.sh --rollback
sudo bash linux-optimizer.sh --rollback --remove-swap --yes
```

**Launcher exit codes (bitmask):** `0` OK · `1` DNS failed/rolled back · `2` timezone failed · `4` optimizer failed.

---

## Standalone Stage 2 (`scripts/ubuntu-optimizer.sh`)

| Option | Action |
|---|---|
| `1` | Apply Everything (update, terminal ads, packages, swap, network, SSH, limits) |
| `2–3` | Update + (packages) + swap + network + SSH + limits |
| `4` | Update & clean the OS (`autoremove --purge`) |
| `5` | Install useful packages |
| `6` | Make SWAP (default `2G`) |
| `7–10` | Network + SSH + limits, or each individually |
| `11` | Rollback managed optimizer changes |

CLI examples:

```bash
sudo ./scripts/ubuntu-optimizer.sh --dry-run --all --profile auto
sudo ./scripts/ubuntu-optimizer.sh --all --profile general-server --ssh-forwarding=no -y
sudo ./scripts/ubuntu-optimizer.sh --network --profile vpn-high-throughput
sudo ./scripts/ubuntu-optimizer.sh --swap --swap-size 4G
sudo ./scripts/ubuntu-optimizer.sh --rollback --remove-swap
```

### Sysctl profiles

| Profile | Intended workload | `ip_forward` | Notes |
|---|---|---|---|
| `balanced` | General VPN/relay | Enabled (+ `accept_ra=2` if RA) | Moderate buffers, `fq` + BBR when available |
| `general-server` | Web/app/database servers | Left untouched | Moderate buffers, disables ICMP redirects, Docker-safe |
| `vpn-high-throughput` | High-bandwidth VPN/relay | Enabled (+ `accept_ra=2` if RA) | Larger buffers, RAM-scaled `tcp_max_orphans` |
| `vpn-low-latency` | Latency/jitter sensitive VPN | Enabled (+ `accept_ra=2` if RA) | Smaller buffers, prefers `fq_codel`, optional `busy_poll` |
| `conservative` | Minimal safe tuning | Left untouched | Small safe tweaks only |
| `auto` | Automatic selection | Matches selected profile | Picks `vpn-high-throughput` vs `balanced` from RAM/CPU/link |

---

## DNS presets

| # | Preset | | # | Preset |
|---|---|---|---|---|
| 1 | Cloudflare | | 8 | Shecan (IR) |
| 2 | Cloudflare Anti-Malware ★ | | 9 | Electro (IR) |
| 3 | Cloudflare Family | | 10 | 403.online (IR) |
| 4 | Google | | 11 | Begzar (IR) |
| 5 | Quad9 | | 12 | Radar Game (IR) |
| 6 | AdGuard | | 13 | Mix: Shecan + Electro (IR) |
| 7 | OpenDNS | | 14/15 | Mix CF+Google / Custom |

---

## Local checks & CI

```bash
bash -n linux-optimizer.sh scripts/ubuntu-optimizer.sh
shellcheck -S warning linux-optimizer.sh scripts/ubuntu-optimizer.sh
bats tests/
```

GitHub Actions automatically runs syntax checks, ShellCheck, Bats unit tests, and Docker smoke tests on Ubuntu 22.04 and 24.04. Pushing a `v*` tag triggers `.github/workflows/release.yml` to publish `SHA256SUMS` alongside the release scripts.

## License

MIT (see [LICENSE](LICENSE))
