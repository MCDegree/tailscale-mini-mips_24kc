# Binary and image sizes

All numbers were measured on 2026-12-20 for **tailscale v1.106.7**
(source tarball sha256 `2d94275c1370e6cf1e759fb292ba2b9907cf96de53094b9af19b12ae52abc38e`,
commit `d2641f8fb86254fe12d145ff57e6846603ef0257`), built with official
**go1.27.4** (`docker.io/library/golang:1.27.4`) for `GOOS=linux GOARCH=mips
GOMIPS=softfloat` (`mips_24kc`), using `-trimpath -buildvcs=false -ldflags "-s -w ..."`.
Builds are reproducible: rebuilding the same tags gives a byte-identical binary.
Sizes are bytes.

## 1. Feature sets (combined binary, `ts_include_cli` unless noted)

| build | tags | unpacked | xz -9e | squashfs-xz 256K | upx --best --lzma |
|---|---|---:|---:|---:|---:|
| full upstream, combined | `ts_include_cli` | 42,926,271 | 8,387,712 | 9,871,360 | – |
| full upstream, daemon only | none | 30,212,287 | 6,419,840 | – | – |
| GuNanOvO 1.106.7 set (14 omits) | see `prior/Makefile.gunan` | 31,654,079 | 6,516,932 | 7,589,888 | 6,576,968 |
| `build_dist.sh --extra-small` + cli (osrouter, nattraversal only) | | 15,728,831 | 3,539,860 | – | – |
| **chosen (`config/featuretags.conf`)** | 79 omits (incl. useroutes kept) | **15,859,903** | **3,561,640** | **4,009,984** | 3,588,524 |
| chosen without cli (daemon only) | | 14,811,327 † | 3,376,312 † | – | – |

† measured on the chosen set without `listenrawdisco` (15,794,367 / 3,553,188 with cli),
i.e. embedding the CLI costs ~1 MB unpacked / ~177 KB xz — far less than a
second binary.

The chosen set is extra-small + `cli` + `advertiseroutes` (+`c2n`) +
`listenrawdisco`: subnet routing costs only ~65 KB unpacked / ~13 KB xz over
upstream's extra-small, and the binary is **2.0× smaller than GuNanOvO's**
(unpacked) and 2.7× smaller than the full upstream combined build.

## 2. Per-feature cost (adding one feature back)

Base: chosen set *without* `listenrawdisco` = 15,794,367 unpacked /
3,553,188 xz. The linker rounds the unpacked file to 64 KiB segments on mips,
so "Δ xz" is the better measure of real cost (≈ what it costs on flash).
Dependencies are added with the feature (`useexitnode` = +peerapiclient,useroutes;
`advertiseexitnode` = +peerapiserver; `ssh` = +dbus,netstack).

| added to chosen set | unpacked | Δ unpacked | xz -9e | Δ xz |
|---|---:|---:|---:|---:|
| `ssh` | 21,037,247 | +5,242,880 | 4,573,572 | +1,020,384 |
| `netstack` | 18,940,095 | +3,145,728 | 4,186,660 | +633,472 |
| `debug` | 16,908,479 | +1,114,112 | 3,765,784 | +212,596 |
| `tailnetlock` | 16,711,871 | +917,504 | 3,738,596 | +185,408 |
| `portmapper+listenrawdisco` | 16,449,727 | +655,360 | 3,697,840 | +144,652 |
| `portmapper` | 16,384,191 | +589,824 | 3,689,476 | +136,288 |
| `logtail` | 16,318,655 | +524,288 | 3,684,312 | +131,124 |
| `dns` | 16,187,583 | +393,216 | 3,634,384 | +81,196 |
| `iptables` | 16,122,047 | +327,680 | 3,627,292 | +74,104 |
| `qrcodes` | 16,122,047 | +327,680 | 3,635,444 | +82,256 |
| `syspolicy` | 16,122,047 | +327,680 | 3,616,676 | +63,488 |
| `relayserver` | 15,990,975 | +196,608 | 3,596,992 | +43,804 |
| `usermetrics` | 15,990,975 | +196,608 | 3,593,272 | +40,084 |
| `clientmetrics` | 15,990,975 | +196,608 | 3,582,552 | +29,364 |
| `useexitnode` | 15,859,903 | +65,536 | 3,575,764 | +22,576 |
| `health` | 15,925,439 | +131,072 | 3,572,164 | +18,976 |
| `useproxy` | 15,990,975 | +196,608 | 3,572,124 | +18,936 |
| `captiveportal` | 15,859,903 | +65,536 | 3,564,672 | +11,484 |
| `cachenetmap` | 15,859,903 | +65,536 | 3,564,132 | +10,944 |
| `hujsonconf` | 15,859,903 | +65,536 | 3,563,864 | +10,676 |
| `advertiseexitnode` | 15,859,903 | +65,536 | 3,563,152 | +9,964 |
| `posture` | 15,859,903 | +65,536 | 3,563,036 | +9,848 |
| `unixsocketidentity` | 15,859,903 | +65,536 | 3,562,840 | +9,652 |
| `listenrawdisco` (**kept**) | 15,859,903 | +65,536 | 3,560,756 | +7,568 |
| `capture` | 15,859,903 | +65,536 | 3,560,724 | +7,536 |
| `ipnbus` | 15,859,903 | +65,536 | 3,558,432 | +5,244 |
| `bakedroots` | 15,794,367 | +0 | 3,558,124 | +4,936 |
| `linkspeed` | 15,794,367 | +0 | 3,556,660 | +3,472 |
| `syslog` | 15,794,367 | +0 | 3,556,432 | +3,244 |
| `tundevstats` | 15,794,367 | +0 | 3,556,192 | +3,004 |
| `cliconndiag` | 15,794,367 | +0 | 3,555,404 | +2,216 |
| `useroutes` | 15,794,367 | +0 | 3,553,292 | +104 |
| `colorable` | 15,794,367 | +0 | 3,552,660 | −528 |

## 3. Feature decisions

Kept: `cli`, `osrouter` (kernel TUN, routes, nftables rules), `nattraversal`
+ `udptransport` (STUN/disco/peer-relay client), `advertiseroutes` + `c2n`
(subnet router, SNAT via `--snat-subnet-routes`), `listenrawdisco` (raw
socket receives disco even when the WAN zone drops tailscaled's UDP port;
7.6 KB xz). DERP is not a feature tag (always present).

Omits checked against the 1.106.7 source:

- **iptables** — safe. `util/linuxfw/detector.go`: with `ts_omit_iptables`
  every path (`auto`, unset, pref hint) returns `FirewallModeNfTables`; the
  nftables runner is untagged Linux code. `TS_DEBUG_FIREWALL_MODE=nftables`
  still works. Saves 74 KB xz.
- **dns** (+linuxdnsfight, resolved, networkmanager, dbus) — safe; tailscaled
  stops managing resolv.conf (desirable: dnsmasq stays in charge). Control/DERP
  names are resolved by Go's resolver + built-in dnsfallback. Cost: no MagicDNS
  / 100.100.100.100 on the router. `--accept-dns` is still accepted (no-op).
- **ipnbus** — safe. `cmd/tailscale/cli/up.go`: without the bus, `tailscale up`
  polls `/localapi/v0/status` every 250 ms and still prints `AuthURL` and the
  device-approval URL. Only 5 KB though; re-add if interactive login feels slow.
- **logtail** (+netlog) — safe; `cmd/tailscaled` skips the log policy when
  `!HasLogTail`, and `--no-logs-no-support` still exists. Saves 131 KB xz and
  the in-RAM log buffer.
- **portmapper** — rejected as keep: 136 KB xz, and on the router it would
  only help behind an upstream (double-)NAT box that speaks UPnP/PCP.
- **netstack** — omitted: kernel TUN only (also removes userspace mode, so
  `--tun=userspace-networking` cannot be a fallback). 633 KB xz.
- **health** — omitted (`tailscale status` shows no health warnings);
  upstream extra-small omits it too.
- **relayserver** — omitted: it is *acting* as a Peer Relay
  (GuNanOvO issue #161 was a user wanting that). The relay *client* lives in
  `nattraversal` and is kept.
- **clientupdate** + **flashappliance** omitted together (GuNanOvO note,
  tailscale#21912). `featuretags` validates the dependency graph at build time.
- **tailnetlock** — omitted (185 KB xz). **A tailnet with Tailnet Lock
  enabled needs this feature**; add `keep tailnetlock`.
- **useroutes/useexitnode/advertiseexitnode** — omitted (not required); costs
  are tiny (≤ 23 KB xz) if wanted later.
- **bakedroots** — omitted; the package depends on `ca-bundle`.
- **oauthkey/identityfederation** — omitted: `--auth-key tskey-auth-…` works;
  OAuth *client secrets* as auth keys do not.

Candidates rejected (would break requirements): `osrouter` (no kernel TUN
config), `nattraversal`/`udptransport` (DERP-only), `advertiseroutes`/`c2n`
(no subnet router), `cli`.

## 4. Compression of the chosen binary (15,859,903 bytes)

| method | bytes | % of raw |
|---|---:|---:|
| gzip -9 | 5,348,376 | 33.7 |
| zstd -19 | 4,113,955 | 25.9 |
| zstd --ultra -22 | 4,113,124 | 25.9 |
| xz -9e | 3,560,756 | 22.5 |
| upx 5.3.1 --best --lzma | 3,588,524 | 22.6 |
| squashfs-xz, 64 KiB blocks | 4,345,856 | 27.4 |
| squashfs-xz, 128 KiB blocks | 4,149,248 | 26.2 |
| **squashfs-xz, 256 KiB blocks (chosen)** | **4,009,984** | **25.3** |
| squashfs-xz, 512 KiB blocks | 3,895,296 | 24.6 |
| squashfs-xz, 1 MiB blocks | 3,809,280 | 24.0 |
| jffs2 estimate, lzma per 4 KiB node | 6,102,264 | 38.5 |
| jffs2 estimate, zlib(3) per 4 KiB node | 7,218,032 | 45.5 |

- squashfs flags: `-comp xz -b 256K -noappend -all-root -no-xattrs -no-exports`,
  fixed timestamps (reproducible). **No BCJ filter exists for MIPS** in
  xz/squashfs-tools (`-Xbcj` offers x86, arm, armthumb, powerpc, sparc, ia64)
  nor in the kernel's xz decoder, so none is used.
- Block size 256 KiB: 1 MiB would save another 200 KB, but each cold page
  fault then decompresses (and with SQUASHFS_FILE_DIRECT populates page cache
  for) a whole 1 MiB block on a 650 MHz core, and the squashfs read/fragment
  caches grow ×4. 128 KiB costs 140 KB more flash. Override with
  `SQSH_BLOCK_SIZE`.
- jffs2 estimate (`python3 -I` script: every 4 KiB page compressed
  independently, lzma lc=0 lp=0 pb=0 dict 8 KiB as in OpenWrt's jffs2 lzma
  patch, or zlib level 3, + 68-byte `jffs2_raw_inode` header, 4-byte padding,
  uncompressed if larger). Real jffs2 also needs erase-block GC slack.
  **Option c1 needs ≈6.1 MB (lzma) to 7.2 MB (zlib) vs 4.0 MB for c2** — c1
  stays rejected.
- UPX for comparison: the chosen binary packs to 3.59 MB (GuNanOvO's set:
  6.58 MB, matching the ~6.6 MB measured on the router), but every exec would
  still unpack ~16 MB of anonymous memory.

## 5. Sanity checks

- `file`: `ELF 32-bit MSB executable, MIPS, MIPS32 version 1 (SYSV), statically linked, stripped`.
- Under host `qemu-mips` (qemu-user 10.1.5, no binfmt registration):
  `tailscaled --version` → `1.106.7 / long version 1.106.7-td2641f8fb-mini /
  go1.27.4`; `tailscale` (symlink) `--help` lists `up down set status …`;
  `tailscaled --help` has `-tun -state -statedir -port -no-logs-no-support`;
  `tailscale up --help` has `--advertise-routes --auth-key --snat-subnet-routes`.
  A UPX-packed build (base set) also runs.
- Starting the daemon under qemu-user (inside an unprivileged `unshare -rn`
  namespace) fails at `netmon.New: parsenetlinkrouteattr: invalid argument` —
  qemu-user's netlink translation for big-endian targets; the unmodified
  full upstream build fails identically, so this is not caused by the omits.
  Runtime verification must happen on the router.
