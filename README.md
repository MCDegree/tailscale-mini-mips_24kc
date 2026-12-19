# tailscale-mini for OpenWrt

A stripped-down, **low-RAM** build of [Tailscale](https://github.com/tailscale/tailscale)
for small OpenWrt routers (16 MB flash / 128 MB RAM), published as a signed apk
feed that rebuilds itself when Tailscale publishes a new release.

- Built only from official `tailscale/tailscale` release tags, with upstream's own
  feature tags (`ts_omit_*`, `cmd/featuretags`). No source patches.
- One combined binary (`tailscaled` + `tailscale` CLI) shipped as a
  **squashfs-xz image that is loop-mounted read-only**, instead of a UPX-packed
  file. The daemon and CLI share the same pages, and the kernel can drop them
  under memory pressure. Nothing is unpacked into RAM.
- Includes a self-updater that is safe on routers with room for only one copy.

Primary target: **OpenWrt 25.12.x, `ath79/generic`, apk arch `mips_24kc`**
(e.g. GL.iNet GL-AR300M16). Other architectures can be enabled with one line in
`config/arches.conf`.

Prior art: [GuNanOvO/openwrt-tailscale](https://github.com/GuNanOvO/openwrt-tailscale)
(feature tag choices, SDK usage, feed layout). See `NOTICE`.

## Why not UPX?

The UPX build fits in flash, but every process started from a UPX-packed
binary first decompresses the whole binary into private, anonymous memory.
Measured on a GL-AR300M16 with a UPX build of 1.106.7, each exec used about
**28–29 MB**. The daemon plus one `tailscale up` call came to ~58 MB that could
not be shared or dropped, and the 128 MB router ran out of memory.

| approach | flash | RAM for the code | shared by daemon & CLI | can the kernel drop it? |
|---|---:|---|---|---|
| UPX `--best --lzma` (GuNanOvO tag set) | 6.6 MB | ~29 MB anonymous **per process** | no | only by swapping |
| xz binary, unpacked to `/tmp` at boot | ~3.6 MB | the whole 15.9 MB binary in tmpfs | yes | only by swapping |
| plain binary on jffs2 (jffs2 compresses each 4 KB chunk on its own) | ~6.1 MB (estimate) | only pages actually used | yes | **yes** |
| **squashfs-xz image, loop-mounted (this project)** | **4.0 MB** | only pages actually used | **yes** | **yes** |

The full reasoning is in [PLAN.md](PLAN.md); all measurements are in [docs/SIZES.md](docs/SIZES.md).

## Measured sizes (v1.106.7, mips_24kc)

Built locally on 2026-12-20 with official Go 1.27.4 (`GOARCH=mips GOMIPS=softfloat`,
`-trimpath -ldflags "-s -w"`). Builds are reproducible (byte-identical).

| build | unpacked | xz -9e | squashfs-xz 256K | UPX lzma |
|---|---:|---:|---:|---:|
| full upstream, CLI included | 42,926,271 | 8,387,712 | 9,871,360 | – |
| GuNanOvO's tag set | 31,654,079 | 6,516,932 | 7,589,888 | 6,576,968 |
| **tailscale-mini (`config/featuretags.conf`)** | **15,859,903** | **3,561,640** | **4,009,984** | 3,588,524 |

The `.apk` is **4,022,548 bytes**, which is about the installed size on flash (squashfs
output barely compresses further). On a router with ~8.5 MB free, that leaves
~4.4 MB free, compared with ~1.9 MB after the UPX package.

Other compressors and block sizes for the same binary: gzip -9 5.35 MB,
zstd -22 4.11 MB, squashfs at 64K/128K/1M blocks 4.35/4.15/3.81 MB. 256K blocks
are the chosen trade-off between image size and how much has to be decompressed
when a page is first needed.

**RAM on the router has not been measured yet.** The expected result is no
anonymous unpacked copy at all: code is demand-paged from the image (typically a
few MB of resident, droppable page cache). The daemon's heap is capped by
`GOMEMLIMIT=32MiB` and `GOGC=50`. Fill in real numbers after the first install:

```sh
grep -E 'VmRSS|RssAnon|RssFile|RssShmem' /proc/$(pidof tailscaled)/status
free; cat /proc/meminfo | grep -E 'Shmem|AnonPages|Cached'
```

### What's in the binary

Kept: `cli`, `osrouter` (kernel TUN, routes, nftables), `nattraversal` +
`udptransport` (DERP, STUN, hole punching, peer-relay client),
`advertiseroutes` + `c2n` (subnet router, SNAT), `useroutes` (`--accept-routes`),
`listenrawdisco`. 80 other features are omitted. Each choice and its cost is in
`config/featuretags.conf` and `docs/SIZES.md`. Things you might miss:

| omitted | effect | cost to add back (xz) |
|---|---|---:|
| `dns` | no MagicDNS on the router itself; dnsmasq keeps control of DNS | 81 KB |
| `tailnetlock` | **won't join a tailnet that has Tailnet Lock enabled** | 185 KB |
| `iptables` | nftables only (the OpenWrt 22.03+ default) | 74 KB |
| `netstack` | no userspace-networking fallback (kernel TUN only) | 633 KB |
| `portmapper` | no UPnP/NAT-PMP/PCP to an upstream NAT | 136 KB |
| `useexitnode` / `advertiseexitnode` | can't use or be an exit node | 23 / 10 KB |
| `ssh`, `taildrop`, `webclient`, `debug`, `logtail`, … | — | see SIZES.md |

To change the set, edit `config/featuretags.conf` (`keep <feature>` /
`omit <feature>`) and rebuild.

## Install (OpenWrt 25.12)

Replace `FEED` with the published feed URL, `https://mcdegree.github.io/tailscale-mini-mips_24kc`.

```sh
# 1. trust the feed's signing key
wget -O /etc/apk/keys/tailscale-mini.pem FEED/public-key.pem
# 2. add the feed
echo "FEED/25.12/$(cat /etc/apk/arch)/packages.adb" >> /etc/apk/repositories.d/customfeeds.list
# 3. install (pulls kmod-tun, kmod-loop, ca-bundle)
apk update && apk add tailscale-mini
```

To replace an existing `tailscale` package (official or GuNanOvO), first back up
`/etc/tailscale/` (it holds the node identity), then `apk del tailscale` and
install. Make sure you have another way into the router while you do this.

Then log in and set up the firewall zone (the exact steps are in
[package/tailscale-mini/files/README-router.md](package/tailscale-mini/files/README-router.md)):

```sh
tailscale up --advertise-routes=192.168.8.0/24 --accept-routes --accept-dns=false
# or: tailscale up --auth-key=tskey-auth-... --accept-routes ...
```

Settings are in `/etc/config/tailscale`: port, `gomemlimit` (32MiB), `gogc` (50),
`no_logs_no_support` (on), extra daemon args and env, `auto_update`.
The firewall mode is set to nftables (`TS_DEBUG_FIREWALL_MODE=nftables`).
State is kept in `/etc/tailscale/` and survives sysupgrade via
`/lib/upgrade/keep.d/tailscale-mini`. The package itself does not survive a
sysupgrade, so reinstall it afterwards (step 3).

## Updates

**Feed side.** `check-upstream.yml` runs every day. When a new stable
`tailscale/tailscale` release appears, it builds, packages, signs and publishes
it (Pages feed + GitHub Release `v<ver>-r<N>`). The feed keeps the newest and
previous version.

**Router side.** `tailscale-mini-update` runs weekly from cron at a random time
(`auto_update '1'`). Flash can't hold two copies, so it:

1. downloads the index and the new package into **RAM** (`/tmp`). The package
   hash is checked against the signed index. If the download or check fails,
   it stops and the installed version is untouched;
2. extracts the new image in RAM, mounts it, and runs `tailscaled --version`.
   If that fails, it stops and nothing is changed;
3. copies the current image to RAM as a rollback, stops tailscale, removes the
   old image from flash, and installs the new one from the RAM cache;
4. starts tailscale and waits up to 60 s for it to respond. If the install or
   start fails, it **restores the old image and restarts it**, and skips that
   version on later runs (`--force` overrides).

Tailscale is down only for the restart (seconds). Manual use:
`tailscale-mini-update --check | --force`, log: `logread -e tailscale-mini-update`.
Don't use plain `apk upgrade` for this package on a nearly full router: apk
writes the new file before removing the old one.

## Build it yourself

Go does not need to be installed. The scripts fall back to the official
`golang` container via podman:

```sh
scripts/build-binary.sh 1.106.7 mips_24kc dist/mips_24kc          # Go build (podman or host Go)
scripts/make-image.sh dist/mips_24kc/tailscaled dist/mips_24kc/tailscale.sqsh
scripts/build-package.sh 1.106.7 mips_24kc dist/mips_24kc/tailscale.sqsh dist/mips_24kc  # OpenWrt 25.12 SDK → .apk
scripts/make-feed.sh dist/pkgs key.pem dist/feed                   # signed packages.adb
```

The source tarball's sha256 and the upstream commit are recorded in
`build-info.json` and in the release notes.

## Repository setup (maintainer)

1. Create the GitHub repo and push.
2. Generate the signing key and store it as the `APK_SIGN_KEY` secret. Commit
   only the public key, as `keys/tailscale-mini.pem`. See [docs/SIGNING.md](docs/SIGNING.md).
3. Settings → Pages → deploy from branch `gh-pages`.
4. Run **Build** with `publish: true`, or wait for the daily check.

All actions are pinned to commit SHAs. `lint.yml` runs actionlint, shellcheck
and yamllint.

## License

Scripts and packaging: BSD-3-Clause ([LICENSE](LICENSE)). Tailscale is
BSD-3-Clause, © Tailscale Inc & contributors. This is not an official Tailscale
build.
