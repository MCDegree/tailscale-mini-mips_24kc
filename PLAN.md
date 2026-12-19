# tailscale-mini-openwrt — plan

A self-maintaining feed of a **stripped-down, low-RAM Tailscale** for small
OpenWrt routers. Builds only from official `tailscale/tailscale` release tags,
packages with the OpenWrt 25.12 SDK (apk v3), signs the feed index, publishes to
GitHub Pages + Releases, and ships a router-side updater that is safe on devices
whose flash can't hold two copies.

Prior art: [GuNanOvO/openwrt-tailscale](https://github.com/GuNanOvO/openwrt-tailscale)
(tags list, SDK usage, feed layout). We reuse its ideas, not its UPX approach.

## 1. Target

| | |
|---|---|
| Primary device | GL.iNet GL-AR300M16 (QCA9531 650 MHz MIPS 24Kc, no FPU, big-endian) |
| OpenWrt | 25.12.x, target `ath79/generic`, apk arch `mips_24kc`, kernel 6.12 |
| Flash | 16 MB NOR, ~8.5 MB free overlay (jffs2) before Tailscale |
| RAM | 128 MB, zram swap available |
| Go target | `GOOS=linux GOARCH=mips GOMIPS=softfloat` |

Arch list lives in `config/arches.conf` (one line per arch: id, GOARCH, GOMIPS/GOARM,
OpenWrt target/subtarget, apk arch). Only `mips_24kc` is enabled now; adding e.g.
`mipsel_24kc`, `arm_cortex-a7_neon-vfpv4`, `aarch64_cortex-a53` is a config line.

## 2. Feature set (build tags)

Combined binary (`ts_include_cli`, `tailscaled` + `tailscale` by argv[0]) built
with `ts_omit_*` tags for everything not required. Must keep:

- login via auth URL and auth key; `tailscale up/down/set/status`
- kernel TUN (`kmod-tun`), subnet router (`--advertise-routes`, SNAT)
- nftables firewall mode (`TS_DEBUG_FIREWALL_MODE=nftables`)
- DERP + NAT traversal (incl. portmapper only if cheap — measured)

The exact list is produced from `cmd/featuretags` for the pinned release and
recorded in `config/featuretags.conf`; size per omitted feature is measured
(`cmd/omitsize` / direct builds) and tabulated in `docs/SIZES.md` and README.
A feature tag that doesn't exist in a given release must not break the build
(the build script filters the list against `featuretags` output).

## 3. RAM — the binding constraint

Measured on the real router (GuNanOvO 1.106.7, UPX `--best --lzma`):
each exec of the packed binary unpacks **~28–29 MB of anonymous memory**.
Daemon + one `tailscale up` CLI = ~58 MB of non-evictable memory → OOM on 128 MB.

### Options

| | Flash | RAM per process | Shared between daemon & CLI | Evictable |
|---|---|---|---|---|
| a. UPX (status quo) | ~6.6 MB | ~29 MB anon each | no | only to swap |
| b. xz of plain binary in pkg, `xz -d` to `/tmp` at boot | ≈ xz size | binary size once in tmpfs (shmem) | yes (page cache of tmpfs file) | only to swap (zram) |
| c1. plain binary on jffs2 overlay (jffs2's own per-4 KB lzma/zlib) | worse ratio (4 KB chunks) | only pages touched | yes | **yes, dropped & re-read** |
| **c2. squashfs-xz image in pkg, loop-mounted read-only at boot** | ≈ xz size (128–256 KB blocks) | only pages touched | yes | **yes, dropped & re-read** |

**Pick c2** (subject to the measurements below confirming it fits ≤ ~6 MB):

- The binary is executed directly from a read-only squashfs mount, so its text
  and rodata are **file-backed page cache**: demand-paged, shared by
  `tailscaled` and every `tailscale` CLI invocation, and droppable under memory
  pressure without swap. No 29 MB unpack per exec, no 20+ MB tmpfs copy.
- Compression ratio is close to whole-file xz (block size tuned; measured).
- Kernel already has squashfs + xz (rootfs is squashfs-xz); needs only
  `kmod-loop` (~10 KB) and busybox `mount -o loop`/`losetup` (verified from
  OpenWrt 25.12 busybox defaults by the router-side work).
- Cost: cold page faults decompress a squashfs block (CPU on a 650 MHz core,
  mostly at start-up). Acceptable; smaller block size trades ratio for latency.

Fallback **b** (tmpfs copy) is kept as a UCI option (`option mode 'tmpfs'`) only if
loop mounting turns out to be unavailable on some image; c1 is recorded as
measured-but-rejected if it doesn't fit flash.

Remaining RAM hygiene (all modes): `GOMEMLIMIT` (default 32MiB), `GOGC` (default
50), `--no-logs-no-support` (no log.tailscale.com upload, no in-RAM log buffer
growth), feature omission (fewer goroutines/allocations), zram recommended.

## 4. Package layout (router)

Package name **`tailscale-mini`** (`PROVIDES: tailscale tailscaled`,
conflicts with `tailscale`). Depends on `kmod-tun`, `kmod-loop`, `ca-bundle`
(and `kmod-nft-nat`/`nftables` pieces already in default 25.12 images).

```
/usr/lib/tailscale-mini/tailscale.sqsh   squashfs-xz image: /tailscaled + /tailscale -> tailscaled
/usr/sbin/tailscaled                     tiny sh wrapper: ensure mounted, exec image binary
/usr/sbin/tailscale                      tiny sh wrapper: ensure mounted, exec image symlink
/usr/libexec/tailscale-mini/mount        mounts image at /var/run/tailscale-mini (idempotent)
/usr/sbin/tailscale-mini-update          safe self-updater (see §6)
/etc/init.d/tailscale                    procd, START=90 STOP=10, respawn
/etc/config/tailscale                    UCI: port, fw_mode, gomemlimit, gogc, extra flags, auto_update
/etc/tailscale/                          state dir (tailscaled.state) — conffile, sysupgrade-kept
/etc/sysupgrade.conf entries             /etc/tailscale/ /etc/config/tailscale (via /lib/upgrade/keep.d/tailscale-mini)
/etc/crontabs/root line                  added by uci-defaults when auto_update=1
```

## 5. Build & publish pipeline (GitHub Actions)

```
check-upstream.yml (cron daily + manual)
  └─ latest tailscale/tailscale release tag (non-prerelease) vs our Releases
     └─ if new → dispatch build.yml with version
build.yml (workflow_dispatch / workflow_call / push to main for test builds)
  1. build-binary  : scripts/build-binary.sh <version> <arch>   (Go toolchain per upstream go.mod/tool/go)
  2. make-image    : scripts/make-image.sh  → tailscale.sqsh
  3. package       : scripts/build-package.sh → OpenWrt 25.12 SDK, prebuilt-binary Makefile → .apk
  4. index + sign  : apk mkndx --sign-key (ECDSA P-256 key from secret APK_SIGN_KEY) → packages.adb
  5. publish       : gh-pages branch (/<openwrt-series>/<arch>/packages.adb + .apk, public key)
                     + GitHub Release v<version>-r<rel> with .apk, binary sha256, sizes
lint.yml (PR/push): actionlint, shellcheck, yamllint
```

- All third-party actions pinned by commit SHA.
- Signing key: user generates locally (`openssl ecparam -name prime256v1 -genkey -noout -out private-key.pem; openssl ec -in private-key.pem -pubout > public-key.pem`), stores private key in repo secret, commits only the public key.
- Build is from the upstream tag tarball with checked sha256 recorded in the release notes; Go build is `-trimpath -buildvcs=false -ldflags "-s -w"` for auditability/reproducibility.
- ipk for 24.10 is optional / later.

## 6. Self-update (router) — flash holds only one copy

`tailscale-mini-update` (cron, default weekly with random minute; also manual):

1. `apk update` (index into RAM), compare installed vs available `tailscale-mini`. Exit if same.
2. Require free RAM/tmpfs ≥ ~3× package size; otherwise exit (log), no change.
3. Download the new `.apk` to `/tmp` and verify its hash against the **signed**
   index (apk-native verification). Failure → delete temp files, exit, nothing touched.
4. Extract the new image in RAM, loop-mount it, run `tailscaled --version` from it.
   Failure → abort, nothing touched.
5. Copy the current image to `/tmp` as rollback. Stop tailscale, unmount,
   remove the old image from flash (frees space), install the new package.
6. Start tailscale; wait for `tailscale status` to report a backend state.
   Any failure in 5–6 → restore old image + start old version. Lock file prevents
   concurrent runs; all steps logged via `logger -t tailscale-mini-update`.

Downtime is only the restart (seconds). Download failure never touches the
installed version.

## 7. Work split (subagents)

| Agent | Owns | Deliverables |
|---|---|---|
| A. build & size research | `config/arches.conf`, `config/featuretags.conf`, `scripts/build-binary.sh`, `scripts/make-image.sh`, `docs/SIZES.md` | local mips_24kc build via podman `golang`, size table per feature choice, compression comparison (xz/zstd/squashfs block sizes/jffs2 estimate), `dist/` binary + image |
| B. packaging, signing, CI | `package/tailscale-mini/Makefile`, `scripts/build-package.sh`, `scripts/make-feed.sh`, `.github/workflows/*`, `docs/SIGNING.md` | SDK-based .apk (test-signed locally with a throwaway key outside the repo), signed `packages.adb`, workflows, lint |
| C. router side | `package/tailscale-mini/files/*` | init script, UCI, wrappers, mount helper, updater, cron/uci-defaults, keep.d; tested in an OpenWrt 25.12 rootfs container where possible |
| Main session | `PLAN.md`, `README.md`, integration | README with measured numbers, final verification |

## 8. Verification

- Local: build mips_24kc binary; check it with `file`, run `--version` under
  qemu-user if available; record sizes. Build test .apk with SDK; inspect contents.
- Lint: actionlint + shellcheck + yamllint (via containers).
- Router install is done by the user (another session owns the router).

## 9. Needs the user

- Repo name/owner and permission to create/push.
- Generate the signing key; add `APK_SIGN_KEY` secret; commit `keys/*.pub`.
- Enable GitHub Pages from the `gh-pages` branch.

## 10. Outcome (2026-12-20)

- **Decision confirmed: c2 (loop-mounted squashfs-xz).** v1.106.7 mips_24kc with the chosen tags:
  binary 15,859,903 B unpacked → image 4,009,984 B (256K blocks) → `.apk` 4,022,548 B,
  installed-size 4,039,329 B. c1 (plain on jffs2) estimated 6.1 MB (lzma) / 7.2 MB (zlib): rejected.
  Option b (tmpfs copy) dropped: extracting from the image needs a loop mount anyway (or `unsquashfs`).
- OpenWrt 25.12 facts (from source): busybox `mount -o loop` enabled by default (no losetup needed),
  `CONFIG_SQUASHFS=y`, `CONFIG_SQUASHFS_XZ=y`, loop is `kmod-loop`. apk-tools 3.0.5: index is signed,
  packages are not; fetch/cache/install verify the package digest against the signed index.
- Feature set: extra-small + cli, advertiseroutes(+c2n), useroutes, listenrawdisco. iptables, dns,
  logtail, portmapper, tailnetlock, netstack omitted (see docs/SIZES.md).
- Go: official Go 1.27.4 from upstream go.mod (not ./tool/go); reproducible builds.
- `PROVIDES` uses virtual `@tailscale @tailscaled` so `apk add tailscale` still picks the official package.
- Not yet verified on the device: loop mount, daemon start (qemu-user can't run netmon), real RAM numbers.
