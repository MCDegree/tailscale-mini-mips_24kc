# tailscale-mini on the router

Not installed on the device; this is the operator's notes for what the
package does and the manual steps it deliberately does not do.

## What gets installed

| Path | Purpose |
|---|---|
| `/usr/lib/tailscale-mini/tailscale.sqsh` | squashfs-xz image: `/tailscaled`, `/tailscale -> tailscaled` |
| `/usr/libexec/tailscale-mini/mount` | loop-mounts the image read-only at `/var/run/tailscale-mini` (idempotent) |
| `/usr/sbin/tailscale`, `/usr/sbin/tailscaled` | small sh wrappers: mount if needed, `exec` the binary in the mount |
| `/etc/init.d/tailscale` | procd service (START=90, STOP=10, respawn) |
| `/etc/config/tailscale` | UCI settings (see comments in the file) |
| `/usr/sbin/tailscale-mini-update` | safe self-updater (cron, weekly) |
| `/usr/libexec/tailscale-mini/pkg-hook` | called by the package's install/upgrade/remove scripts |
| `/etc/uci-defaults/99-tailscale-mini` | runs once per install: fills missing UCI options, adds the cron entry |
| `/lib/upgrade/keep.d/tailscale-mini` | keeps `/etc/config/tailscale` and `/etc/tailscale/` across sysupgrade |

Because the binary runs straight from the read-only squashfs mount, its code
is ordinary page cache: shared between `tailscaled` and every `tailscale` CLI
call, and dropped/re-read under memory pressure. Nothing is unpacked into RAM
per exec (as UPX does, ~29 MB each).

Requirements, all checked against OpenWrt 25.12 sources: `kmod-loop` and
`kmod-tun` (package dependencies); busybox `mount` with loop support
(`CONFIG_BUSYBOX_DEFAULT_FEATURE_MOUNT_LOOP=y`, the default); squashfs + xz in
the kernel (`CONFIG_SQUASHFS=y`, `CONFIG_SQUASHFS_XZ=y` in
`target/linux/generic/config-6.12`). `losetup` and `unsquashfs` are not needed.

There is no "copy the binary to tmpfs" mode: getting the binary out of the image
needs either a loop mount (and then running from the mount is strictly better)
or `unsquashfs` (an extra package, plus a non-evictable ~20 MB copy in RAM).

## Replacing another tailscale package

Remove the other package first (`apk del tailscale`); `/etc/tailscale/` (node
identity) is kept, so the router rejoins without logging in again. If you had
edited that package's `/etc/init.d/tailscale` or `/etc/config/tailscale`, apk
keeps your edited file and installs ours as `*.apk-new`. Move ours into place:

```sh
mv /etc/init.d/tailscale.apk-new /etc/init.d/tailscale
[ -f /etc/config/tailscale.apk-new ] && mv /etc/config/tailscale.apk-new /etc/config/tailscale
/etc/init.d/tailscale restart
```

(Seen on a GL-AR300M16 coming from GuNanOvO's package with a hand-edited init
script.)

## First start

```sh
tailscale up --advertise-routes=192.168.1.0/24 --accept-dns=false
# open the printed login URL, then approve the subnet route in the admin console
```

To reach subnets that a router at *another* site advertises (e.g. its file
shares), add `--accept-routes`. Use an auth key instead of the URL:
`tailscale up --auth-key=tskey-...`.
Settings live in `/etc/config/tailscale`; apply changes with
`/etc/init.d/tailscale reload` (also re-syncs the cron entry).

## Firewall (manual, not done by the package)

Subnet routing needs a zone for `tailscale0` that may forward to the LAN:

```sh
uci set network.tailscale=interface
uci set network.tailscale.proto='none'
uci set network.tailscale.device='tailscale0'
uci commit network

uci add firewall zone
uci set firewall.@zone[-1].name='tailscale'
uci set firewall.@zone[-1].input='ACCEPT'
uci set firewall.@zone[-1].output='ACCEPT'
uci set firewall.@zone[-1].forward='ACCEPT'
uci set firewall.@zone[-1].masq='1'
uci set firewall.@zone[-1].mtu_fix='1'
uci add_list firewall.@zone[-1].network='tailscale'
uci add firewall forwarding
uci set firewall.@forwarding[-1].src='tailscale'
uci set firewall.@forwarding[-1].dest='lan'
uci add firewall forwarding
uci set firewall.@forwarding[-1].src='lan'
uci set firewall.@forwarding[-1].dest='tailscale'
uci commit firewall
/etc/init.d/network reload; /etc/init.d/firewall reload
```

`masq` makes LAN hosts see traffic from the router's LAN address, so they need
no route back to 100.64.0.0/10. Tailscale itself only needs outbound UDP; open
UDP 41641 from `wan` only if you want direct (non-DERP) connections through a
strict upstream NAT.

## Updates

`tailscale-mini-update` runs weekly from `/etc/crontabs/root` at a random slot
when `option auto_update '1'` (default). Set `update_schedule` to a cron
expression to choose the slot; set `auto_update '0'` and reload to remove the
cron entry. Manual use:

```sh
tailscale-mini-update --check     # exit 10 if an update is available, 0 if not
tailscale-mini-update             # update now
tailscale-mini-update --force     # also reinstall the same / a rolled-back version
logread -e tailscale-mini-update
```

Steps: `apk update` into a RAM-only cache dir; check free RAM (needs about
package + image + current image + 8 MiB) and flash; `apk cache download` (apk
checks the file's SHA-256 against the signed `packages.adb`); extract and
test-mount the new image in `/tmp`, run `tailscaled --version`; copy the current
image to `/tmp`; stop tailscale; unmount; delete the old image from flash;
`apk add --upgrade --no-network` from the RAM cache (hash verified again);
restart; wait up to 60 s for the daemon to answer `tailscale status`.
Download/verify/test failures change nothing. Install or start failures put
the saved image back and restart it; the failed version is remembered in
`/etc/tailscale/.tailscale-mini-update.rolledback` and skipped until a newer
release appears (or `--force`).

Exit codes: 0 ok/up to date, 1 error (nothing changed), 2 already running,
3 not enough RAM/flash, 4 index/download/verification failed, 5 new image
failed its test, 6 install/start failed and the old version was restored,
7 rollback failed (check the router!), 10 `--check`: update available,
11 `--cron` with auto_update disabled.

A plain `apk upgrade` also works when flash has room for two copies of the
image. On small flash apk should fail with "No space left on device" while
writing the new image (old files are only replaced at commit), leaving the old
version running; use `tailscale-mini-update` there. (Not tested on a device.)

## Sysupgrade (firmware upgrades)

The package is not part of the firmware image, so a sysupgrade removes it.
It comes back by itself: `/lib/upgrade/keep.d/tailscale-mini` keeps
`/etc/config/tailscale`, `/etc/tailscale/` (node identity),
`/etc/apk/keys/tailscale-mini.pem` and `/etc/tailscale-mini/restore`, and
OpenWrt keeps `/etc/crontabs/root` and
`/etc/apk/repositories.d/customfeeds.list`. A cron line

    */30 * * * * [ -x /usr/sbin/tailscale-mini-update ] || /bin/sh /etc/tailscale-mini/restore

runs the restore hook every 30 minutes while the package is missing. Once the
router has internet it runs `apk update && apk add tailscale-mini` (plus
`zram-swap` if it was installed), the service starts with the kept identity,
and the router rejoins the tailnet without a new login. Progress:
`logread -e tailscale-mini-restore`.

`apk del tailscale-mini` removes the restore line and hook, so a deliberate
removal is not undone. `sysupgrade -n` (discard settings) keeps nothing, so
the package, feed and login all have to be set up again.

## Troubleshooting

```sh
/usr/libexec/tailscale-mini/mount status && echo mounted
grep tailscale-mini /proc/mounts
cat /sys/block/loop*/loop/backing_file
logread -e tailscale
/etc/init.d/tailscale info
```
