# Test log

Device: GL.iNet GL-AR300M16 (ath79/generic, mips_24kc, 128 MB RAM, 16 MB NOR),
OpenWrt 25.12.6, zram-swap installed. Package: tailscale-mini 1.106.7-r1/-r2
from this repository's feed. Date: 2026-12-19/20.

## Memory (vs GuNanOvO's UPX build of the same Tailscale version)

| | UPX build | tailscale-mini |
|---|---|---|
| tailscaled RSS | 39.7 MB | 22.6 MB |
| non-reclaimable unpacked copy (shmem) | 28.5 MB | 0 |
| reclaimable code (file-backed) | 0.7 MB | 15.2 MB |
| MemAvailable, idle | 24.8 MB | 36–53 MB |
| extra RAM per `tailscale` CLI call | ~29 MB | ~1 MB |
| flash free after install | 1.9 MB | 4.3–4.4 MB |

UPX build: the daemon plus one `tailscale up` hit the OOM killer three times.

## Router tests (all passed, 0 OOM kills throughout)

| test | result |
|---|---|
| cold reboot | service, loop mount, zram, cron, GOMEMLIMIT back in ~90 s; MemAvailable 53 MB |
| rejoin after reboot | `Running` 10 s after internet was available, no re-login |
| 20 concurrent `tailscale status` + `netcheck` | lowest MemAvailable 23.8 MB |
| 5 × `tailscale down` / `up` | all exit 0 |
| 3 × service restart | `Running` after 8 s each; lowest MemAvailable 45.6 MB |
| forced self-update (r1 → r1 from feed) | exit 0 in 94 s, rejoined |
| cron-mode self-update (r1 → r2) | exit 0 in 96 s, rejoined, restore hook installed |
| update with no internet | exit 4, nothing changed, daemon not restarted |
| update with feed key removed (untrusted index) | exit 4, nothing changed |
| update with too little RAM (tmpfs filled) | exit 3 before touching anything |
| two updates at once | second exits 2 (lock) |
| sysupgrade with kept settings (same 25.12.6 image) | package removed as expected; key, feed, cron, restore hook, identity kept; cron restore at the next :30 reinstalled tailscale-mini + zram-swap in 53 s; rejoined without login |
| `apk del tailscale-mini` | cron lines and restore hook removed, identity kept |
| `apk add tailscale-mini` again | hooks back, rejoined without login |

## CI tests (all passed)

| test | result |
|---|---|
| push to main | lint + build (no publish) |
| `build.yml` dispatch, publish | feed signed and pushed to gh-pages, release created; previous version kept in feed |
| `check-upstream` routine run | "already released", build skipped; keepalive no-op |
| `check-upstream` `test_build=true` | reusable build path ran, publish skipped |
| `check-upstream` `test_failure=true` | failure issue opened (then closed) |
| half-published OpenWrt point release (25.12.7 dir without SDK) | resolver falls back to 25.12.6 |

## Not covered

- A real new upstream Tailscale release (the path is exercised via `test_build`).
- A sysupgrade to a *different* OpenWrt release (kmod versions come from the
  router's own feeds, so this should work, but it is untested).
- `sysupgrade -n` (discards all settings by design; nothing is restored).
