#!/usr/bin/env bash
# Package a prebuilt tailscale-mini squashfs image as an OpenWrt apk (v3).
#
# Usage:
#   scripts/build-package.sh <tailscale-version> <arch-id> <tailscale.sqsh> <outdir>
#   scripts/build-package.sh --resolve-release      # print newest $OPENWRT_SERIES.x
#   scripts/build-package.sh --fetch-sdk <arch-id>  # download+verify+extract SDK,
#                                                   # print its path (make-feed.sh
#                                                   # uses its staging_dir/host/bin/apk)
#
# What it does:
#   - Downloads the official OpenWrt SDK for the arch's target/subtarget
#     (config/arches.conf) from downloads.openwrt.org: newest point release
#     of $OPENWRT_SERIES unless $OPENWRT_RELEASE is set. The tarball is checked
#     against the release's sha256sums and cached in work/dl, the extracted
#     SDK in work/sdk.
#   - Copies package/tailscale-mini into the SDK, puts the image at
#     package/tailscale-mini/image/tailscale.sqsh and runs
#       make package/tailscale-mini/compile NO_DEPS=1
#     OpenWrt 25.12 SDKs have CONFIG_USE_APK=y, so the result is
#     bin/packages/<apk-arch>/base/tailscale-mini-<ver>-r<rel>.apk, created by
#     the SDK's own `apk mkpkg`. Packages are not signed individually; the
#     feed index (scripts/make-feed.sh) is signed and pins each package's hash.
#   - Go is NOT used inside the SDK (the binary comes from build-binary.sh), so
#     no feeds need to be updated and the SDK's golang version is irrelevant.
#   - In CI (GITHUB_ACTIONS=true) it runs natively on the runner. Locally it
#     re-executes itself in a podman/docker container (ubuntu:24.04 plus the
#     SDK host dependencies, built once as localhost/tailscale-mini-sdk-host)
#     as the calling non-root user.
#
# Output in <outdir>: tailscale-mini-<ver>-r<rel>.apk, <that>.sha256,
# openwrt-release.txt (SDK release used).
#
# Environment:
#   OPENWRT_SERIES   release series (default 25.12)
#   OPENWRT_RELEASE  exact release, e.g. 25.12.6 (default: newest in series)
#   OPENWRT_MIRROR   default https://downloads.openwrt.org
#   PKG_RELEASE      package release number (default 1)
#   OPENWRT_TARGET   override "target/subtarget" (default: config/arches.conf)
#   APK_ARCH         override apk arch (default: config/arches.conf)
#   CONTAINER        podman | docker | none (default: none in CI, else podman
#                    or docker if installed)
#   JOBS             make -j (default 2)
#   PKG_SRC_DIR      package directory (default package/tailscale-mini)
#   WORK             cache directory (default <repo>/work)
#
# Driving the SDK with NO_DEPS=1 and indexing with `apk mkndx` follows
# GuNanOvO/openwrt-tailscale's build_scripts/build_apk.sh
# (https://github.com/GuNanOvO/openwrt-tailscale, BSD-3-Clause). Thanks!
set -euo pipefail

die() { echo "build-package: error: $*" >&2; exit 1; }
log() { echo "build-package: $*" >&2; }

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
WORK=${WORK:-$REPO_ROOT/work}
PKG_SRC_DIR=${PKG_SRC_DIR:-$REPO_ROOT/package/tailscale-mini}
ARCHES_CONF=$REPO_ROOT/config/arches.conf

OPENWRT_SERIES=${OPENWRT_SERIES:-25.12}
OPENWRT_MIRROR=${OPENWRT_MIRROR:-https://downloads.openwrt.org}
PKG_RELEASE=${PKG_RELEASE:-1}
JOBS=${JOBS:-2}
HOST_IMAGE=${HOST_IMAGE:-docker.io/library/ubuntu:24.04}
SDK_HOST_DEPS="build-essential ca-certificates curl file gawk gettext git \
libncurses-dev libssl-dev python3 python3-setuptools rsync unzip wget xz-utils zstd"

fetch() { # <url> <dest>
	curl -fsSL --retry 3 --retry-delay 5 -o "$2.part" "$1" && mv "$2.part" "$2"
}

resolve_release() {
	if [ -n "${OPENWRT_RELEASE:-}" ]; then
		echo "$OPENWRT_RELEASE"
		return
	fi
	local rels rel t s
	rels=$(curl -fsSL --retry 3 "$OPENWRT_MIRROR/releases/" |
		grep -oE "href=\"${OPENWRT_SERIES//./\\.}\.[0-9]+/\"" |
		sed -E 's/^href="//; s/\/"$//' | sort -V -r)
	[ -n "$rels" ] || die "no $OPENWRT_SERIES.x release found on $OPENWRT_MIRROR"
	# A new point release's directory appears before its SDKs are uploaded.
	# Pick the newest release whose SDK is actually listed for the first
	# enabled target, so a half-published release doesn't break the build.
	read -r _ _ _ t s _ < <(sed -e 's/#.*$//' "$ARCHES_CONF" | awk 'NF >= 6 { print; exit }') || true
	if [ -z "${t:-}" ] || [ -z "${s:-}" ]; then
		echo "$rels" | head -n1
		return
	fi
	local sums
	for rel in $rels; do
		# capture first: 'curl | grep -q' trips pipefail when grep exits early
		sums=$(curl -fsSL --retry 2 "$OPENWRT_MIRROR/releases/$rel/targets/$t/$s/sha256sums" 2>/dev/null) || sums=
		if grep -qE '[ *]openwrt-sdk-.*\.Linux-x86_64\.tar\.(zst|xz)$' <<<"$sums"; then
			echo "$rel"
			return
		fi
		log "OpenWrt $rel: no SDK for $t/$s yet, trying an older release" >&2
	done
	die "no $OPENWRT_SERIES.x release with an SDK for $t/$s on $OPENWRT_MIRROR"
}

# config/arches.conf (owned by build-binary.sh): '#' comments, columns
#   id goarch govariant target subtarget apk_arch
lookup_arch() { # <arch-id> -> TARGET SUBTARGET APK_ARCH
	local id=$1 _id _goarch _govariant t s a
	if [ -z "${OPENWRT_TARGET:-}" ] || [ -z "${APK_ARCH:-}" ]; then
		[ -f "$ARCHES_CONF" ] || die "$ARCHES_CONF missing (or set OPENWRT_TARGET and APK_ARCH)"
		read -r _id _goarch _govariant t s a < <(
			sed -e 's/#.*$//' "$ARCHES_CONF" | awk -v id="$id" '$1 == id { print; exit }'
		) || die "arch '$id' not enabled in $ARCHES_CONF"
		: "${OPENWRT_TARGET:=$t/$s}"
		: "${APK_ARCH:=$a}"
	fi
	[[ $OPENWRT_TARGET == ?*/?* ]] || die "no OpenWrt target/subtarget for $id"
	[ -n "$APK_ARCH" ] || die "no apk arch for $id"
	TARGET=${OPENWRT_TARGET%/*}
	SUBTARGET=${OPENWRT_TARGET#*/}
}

fetch_sdk() { # -> SDK (path), OPENWRT_RELEASE
	OPENWRT_RELEASE=$(resolve_release)
	[[ $OPENWRT_RELEASE =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "bad OpenWrt release '$OPENWRT_RELEASE'"
	local base=$OPENWRT_MIRROR/releases/$OPENWRT_RELEASE/targets/$TARGET/$SUBTARGET
	local dl=$WORK/dl sums line sha file
	mkdir -p "$dl"
	sums=$dl/sha256sums-$OPENWRT_RELEASE-$TARGET-$SUBTARGET
	fetch "$base/sha256sums" "$sums"
	line=$(grep -E '[ *]openwrt-sdk-.*\.Linux-x86_64\.tar\.(zst|xz)$' "$sums" | head -n1)
	[ -n "$line" ] || die "no SDK listed in $base/sha256sums"
	sha=${line%% *}
	file=${line##*[ *]}
	if ! (cd "$dl" && echo "$sha  $file" | sha256sum -c --status 2>/dev/null); then
		log "downloading $base/$file"
		fetch "$base/$file" "$dl/$file"
		(cd "$dl" && echo "$sha  $file" | sha256sum -c --quiet) || die "sha256 mismatch: $file"
	fi
	log "OpenWrt $OPENWRT_RELEASE SDK $file sha256 $sha OK"
	SDK=$WORK/sdk/${file%.tar.*}
	if [ "$(cat "$SDK/.tsmini-sdk-sha256" 2>/dev/null)" != "$sha" ]; then
		log "extracting SDK to $SDK"
		rm -rf "$SDK"
		mkdir -p "$SDK"
		case $file in
		*.zst) tar -I zstd -xf "$dl/$file" -C "$SDK" --strip-components=1 ;;
		*.xz) tar -xJf "$dl/$file" -C "$SDK" --strip-components=1 ;;
		esac
		echo "$sha" >"$SDK/.tsmini-sdk-sha256"
	fi
}

case ${1:-} in
--resolve-release)
	resolve_release
	exit 0
	;;
--fetch-sdk)
	[ $# -eq 2 ] || die "usage: $0 --fetch-sdk <arch-id>"
	lookup_arch "$2"
	fetch_sdk
	echo "$SDK"
	exit 0
	;;
esac

[ $# -eq 4 ] || die "usage: $0 <tailscale-version> <arch-id> <tailscale.sqsh> <outdir>"
VERSION=${1#v}
ARCH_ID=$2
SQSH=$3
OUTDIR=$4

[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "bad version '$VERSION' (want X.Y.Z)"
[[ $PKG_RELEASE =~ ^[0-9]+$ ]] || die "bad PKG_RELEASE '$PKG_RELEASE'"
[ -f "$SQSH" ] || die "image not found: $SQSH"
[ -f "$PKG_SRC_DIR/Makefile" ] || die "no Makefile in $PKG_SRC_DIR"
# The build below cd's into the SDK, so relative paths must be resolved now
# (otherwise the .apk lands in $SDK/<outdir> instead of the caller's <outdir>).
SQSH=$(cd "$(dirname "$SQSH")" && pwd)/$(basename "$SQSH")
mkdir -p "$OUTDIR"
OUTDIR=$(cd "$OUTDIR" && pwd)
PKG_SRC_DIR=$(cd "$PKG_SRC_DIR" && pwd)
WORK=$(mkdir -p "$WORK" && cd "$WORK" && pwd)

# ---------------------------------------------------------------- container ---
if [ -z "${CONTAINER:-}" ]; then
	if [ "${GITHUB_ACTIONS:-}" = true ]; then
		CONTAINER=none
	elif command -v podman >/dev/null; then
		CONTAINER=podman
	elif command -v docker >/dev/null; then
		CONTAINER=docker
	else
		CONTAINER=none
	fi
fi

if [ "$CONTAINER" != none ]; then
	SQSH_ABS=$(cd "$(dirname "$SQSH")" && pwd)/$(basename "$SQSH")
	mkdir -p "$OUTDIR" "$WORK"
	OUT_ABS=$(cd "$OUTDIR" && pwd)
	img=localhost/tailscale-mini-sdk-host:ubuntu24.04
	if ! "$CONTAINER" image inspect "$img" >/dev/null 2>&1; then
		log "building SDK host image $img from $HOST_IMAGE"
		ctx=$(mktemp -d)
		printf 'FROM %s\nRUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends %s && rm -rf /var/lib/apt/lists/*\n' \
			"$HOST_IMAGE" "$SDK_HOST_DEPS" |
			"$CONTAINER" build --memory 2g -t "$img" -f - "$ctx"
		rmdir "$ctx"
	fi
	userargs=(--user "$(id -u):$(id -g)")
	[ "$CONTAINER" = podman ] && userargs=(--userns=keep-id "${userargs[@]}")
	log "running in $CONTAINER ($img)"
	# Same paths inside and outside, so the extracted SDK (which records
	# absolute paths) is reusable both in the container and on the host.
	WORK_ABS=$(cd "$WORK" && pwd)
	PKG_ABS=$(cd "$PKG_SRC_DIR" && pwd)
	exec "$CONTAINER" run --rm --memory 2g --security-opt label=disable \
		"${userargs[@]}" \
		-e HOME=/tmp -e CONTAINER=none -e WORK="$WORK_ABS" -e PKG_SRC_DIR="$PKG_ABS" \
		-e OPENWRT_SERIES -e OPENWRT_RELEASE -e OPENWRT_MIRROR -e PKG_RELEASE \
		-e OPENWRT_TARGET -e APK_ARCH -e JOBS \
		-v "$REPO_ROOT:$REPO_ROOT:ro" \
		-v "$WORK_ABS:$WORK_ABS" \
		-v "$PKG_ABS:$PKG_ABS:ro" \
		-v "$SQSH_ABS:/in/tailscale.sqsh:ro" \
		-v "$OUT_ABS:/out" \
		-w "$WORK_ABS" "$img" \
		bash "$REPO_ROOT/scripts/build-package.sh" "$VERSION" "$ARCH_ID" /in/tailscale.sqsh /out
fi

# ------------------------------------------------------------------- build ---
lookup_arch "$ARCH_ID"
log "arch $ARCH_ID: target $TARGET/$SUBTARGET, apk arch $APK_ARCH"
fetch_sdk

PKGSRC=$SDK/package/tailscale-mini
rm -rf "$PKGSRC"
mkdir -p "$PKGSRC/image"
cp -a "$PKG_SRC_DIR/." "$PKGSRC/"
rm -rf "$PKGSRC/image"/*
cp "$SQSH" "$PKGSRC/image/tailscale.sqsh"

cd "$SDK"
# Select only our package; the SDK's default config would otherwise build
# every package it knows about.
cat >.config <<-EOF
	CONFIG_ALL_NONSHARED=n
	CONFIG_ALL_KMODS=n
	CONFIG_ALL=n
	CONFIG_SIGNED_PACKAGES=n
	CONFIG_PACKAGE_tailscale-mini=m
EOF
make defconfig >/dev/null
grep -q '^CONFIG_PACKAGE_tailscale-mini=m' .config ||
	die "tailscale-mini not selectable in the SDK config"
grep -q '^CONFIG_USE_APK=y' .config || die "SDK does not build apk packages"

export TSMINI_VERSION=$VERSION TSMINI_RELEASE=$PKG_RELEASE
make package/tailscale-mini/clean >/dev/null 2>&1 || true
# NO_DEPS=1: kmod-tun, kmod-loop and ca-bundle are runtime-only dependencies;
# without it the SDK would build every kernel module first.
make package/tailscale-mini/compile NO_DEPS=1 -j"$JOBS" V=s

APK=bin/packages/$APK_ARCH/base/tailscale-mini-$VERSION-r$PKG_RELEASE.apk
if [ ! -f "$APK" ]; then
	find bin -name '*.apk' >&2
	die "expected $APK was not produced"
fi

mkdir -p "$OUTDIR"
name=$(basename "$APK")
cp "$APK" "$OUTDIR/$name"
(cd "$OUTDIR" && sha256sum "$name" >"$name.sha256")
echo "$OPENWRT_RELEASE" >"$OUTDIR/openwrt-release.txt"
log "built $OUTDIR/$name ($(stat -c %s "$OUTDIR/$name") bytes)"
