#!/usr/bin/env bash
# Pack the combined tailscale binary into a read-only squashfs-xz image that
# the router loop-mounts and executes in place (PLAN.md option c2).
#
# Usage:
#   scripts/make-image.sh <tailscaled-binary> <out.sqsh>
#
# Image contents (all owned by root, fixed timestamps => reproducible):
#   /tailscaled              mode 0755, the combined binary
#   /tailscale -> tailscaled symlink; argv[0] "tailscale" runs the CLI
#
# Next to <out.sqsh> it upserts the image's line in SHA256SUMS and sizes.txt
# (same files scripts/build-binary.sh writes).
#
# Environment (optional):
#   SQSH_BLOCK_SIZE  squashfs block size, default 256K (see docs/SIZES.md:
#                    1M saves only ~2% more but every cold page fault then
#                    decompresses 1 MiB on a 650 MHz MIPS core)
#   SQSH_XZ_BCJ      value for -Xbcj (x86,arm,armthumb,powerpc,sparc,ia64);
#                    default none. There is no MIPS BCJ filter in xz/the
#                    kernel, so leave it empty for mips_24kc. Only set it if
#                    the target kernel has the matching CONFIG_XZ_DEC_* enabled.
#   SOURCE_DATE_EPOCH  timestamp stored in the image, default 0
set -euo pipefail

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[ $# -eq 2 ] || die "usage: $0 <tailscaled-binary> <out.sqsh>"
BIN=$1
OUT=$2
[ -f "$BIN" ] && [ -s "$BIN" ] || die "binary '$BIN' missing or empty"
command -v mksquashfs >/dev/null || die "mksquashfs not found (apt install squashfs-tools)"

BS=${SQSH_BLOCK_SIZE:-256K}
EPOCH=${SOURCE_DATE_EPOCH:-0}

OUT_DIR=$(dirname "$OUT")
mkdir -p "$OUT_DIR"
OUT_DIR=$(cd "$OUT_DIR" && pwd)
OUT="$OUT_DIR/$(basename "$OUT")"
NAME=$(basename "$OUT")

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp "$BIN" "$STAGE/tailscaled"
chmod 0755 "$STAGE/tailscaled"
ln -s tailscaled "$STAGE/tailscale"
chmod 0755 "$STAGE"
touch -h -d "@$EPOCH" "$STAGE/tailscaled" "$STAGE/tailscale" "$STAGE"

args=(-comp xz -b "$BS" -noappend -all-root -no-xattrs -no-exports -quiet -no-progress)
[ -n "${SQSH_XZ_BCJ:-}" ] && args+=(-Xbcj "$SQSH_XZ_BCJ")
# Reproducible output (squashfs-tools >= 4.4); older versions honour SOURCE_DATE_EPOCH.
# mksquashfs refuses to get both, so use exactly one of them.
help=$(mksquashfs -help 2>&1 || true)
if grep -q -- '-all-time' <<<"$help"; then
	args+=(-mkfs-time "$EPOCH" -all-time "$EPOCH")
	run=(env -u SOURCE_DATE_EPOCH mksquashfs)
else
	run=(env "SOURCE_DATE_EPOCH=$EPOCH" mksquashfs)
fi

rm -f "$OUT"
"${run[@]}" "$STAGE" "$OUT" "${args[@]}" >/dev/null

# Sanity check: listing must contain exactly our two entries.
if command -v unsquashfs >/dev/null; then
	list=$(unsquashfs -lc "$OUT" | sed 's|^squashfs-root||' | sort | tr '\n' ' ')
	[ "$list" = "/tailscale /tailscaled " ] || die "unexpected image contents: $list"
fi

upsert() { # <file> <key> <line>
	local file=$1 key=$2 line=$3
	touch "$file"
	awk -v k="$key" '!($1 == k || $2 == k)' "$file" > "$file.tmp"
	printf '%s\n' "$line" >> "$file.tmp"
	mv "$file.tmp" "$file"
}
SIZE=$(stat -c %s "$OUT")
SHA=$(sha256sum "$OUT" | awk '{print $1}')
upsert "$OUT_DIR/SHA256SUMS" "$NAME" "$SHA  $NAME"
upsert "$OUT_DIR/sizes.txt" "$NAME" "$NAME $SIZE squashfs-xz-b$BS${SQSH_XZ_BCJ:+-bcj-$SQSH_XZ_BCJ}"
printf '==> OK: %s  %s bytes  (xz, block %s)  sha256 %s\n' "$OUT" "$SIZE" "$BS" "$SHA" >&2
