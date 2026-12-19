#!/usr/bin/env bash
# make-feed.sh <pkgdir> <private-key.pem> <outdir>
#
# Builds a signed apk v3 repository (feed) for GitHub Pages from the .apk
# files in <pkgdir> (searched recursively). Layout produced:
#
#   <outdir>/public-key.pem                       -> /etc/apk/keys/tailscale-mini.pem
#   <outdir>/index.html
#   <outdir>/<series>/<apk-arch>/packages.adb      signed index (ECDSA P-256)
#   <outdir>/<series>/<apk-arch>/*.apk
#
# The apk arch of each package is read from the package itself, so one call
# can index several arches. Existing .apk files already in
# <outdir>/<series>/<apk-arch>/ are kept (the publish job prunes old versions
# before calling this) and re-indexed together with the new ones.
#
# Router side (OpenWrt 25.12):
#   wget -O /etc/apk/keys/tailscale-mini.pem <feed>/public-key.pem
#   echo <feed>/25.12/mips_24kc/packages.adb >> /etc/apk/repositories.d/customfeeds.list
#   apk update && apk add tailscale-mini
#
# Environment:
#   APK              path to an apk v3 binary (default: the host apk of the
#                    newest SDK under work/sdk, as built by build-package.sh)
#   OPENWRT_SERIES   feed directory name (default 25.12)
#   FEED_URL         public base URL, only used for index.html text
#
# Index creation follows GuNanOvO/openwrt-tailscale's build_apk.sh
# (`apk mkndx --sign-key`), https://github.com/GuNanOvO/openwrt-tailscale.
set -euo pipefail

die() { echo "make-feed: error: $*" >&2; exit 1; }
log() { echo "make-feed: $*" >&2; }

[ $# -eq 3 ] || die "usage: $0 <pkgdir> <private-key.pem> <outdir>"
PKGDIR=$1
KEY=$2
OUTDIR=$3
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
OPENWRT_SERIES=${OPENWRT_SERIES:-25.12}
FEED_URL=${FEED_URL:-https://mcdegree.github.io/tailscale-mini-mips_24kc}

[ -d "$PKGDIR" ] || die "no such directory: $PKGDIR"
[ -f "$KEY" ] || die "no such key: $KEY"

if [ -z "${APK:-}" ]; then
	APK=$(find "$REPO_ROOT/work/sdk" -maxdepth 5 -path '*/staging_dir/host/bin/apk' 2>/dev/null |
		sort -V | tail -n1)
	[ -n "$APK" ] || die "no SDK host apk found under work/sdk; set APK=/path/to/apk"
fi
"$APK" --version >/dev/null 2>&1 || die "cannot run $APK"
log "using $("$APK" --version | head -n1)"

# The key must be an EC P-256 private key in PEM form; derive the public key.
command -v openssl >/dev/null || die "openssl required"
grep -q 'prime256v1' <<<"$(openssl ec -in "$KEY" -noout -text 2>/dev/null)" ||
	die "$KEY is not an ECDSA prime256v1 private key"
mkdir -p "$OUTDIR"
openssl ec -in "$KEY" -pubout -out "$OUTDIR/public-key.pem" 2>/dev/null
KEYS_DIR=$(mktemp -d)
trap 'rm -rf "$KEYS_DIR"' EXIT
# apk names the signature after the key file's basename; the router must store
# the public key under the same name in /etc/apk/keys/.
KEY_NAME=tailscale-mini.pem
cp "$OUTDIR/public-key.pem" "$KEYS_DIR/$KEY_NAME"
install -m600 "$KEY" "$KEYS_DIR/$KEY_NAME.priv"

mapfile -t pkgs < <(find "$PKGDIR" -type f -name '*.apk' | sort)
[ ${#pkgs[@]} -gt 0 ] || die "no .apk files in $PKGDIR"

declare -A arches=()
for p in "${pkgs[@]}"; do
	arch=$("$APK" adbdump "$p" 2>/dev/null | awk '$1 == "arch:" { print $2; exit }')
	[ -n "$arch" ] || die "cannot read arch of $p"
	dest=$OUTDIR/$OPENWRT_SERIES/$arch
	mkdir -p "$dest"
	[ "$(cd "$(dirname "$p")" && pwd)" = "$(cd "$dest" && pwd)" ] || cp "$p" "$dest/"
	arches[$arch]=1
done

for arch in "${!arches[@]}"; do
	dest=$OUTDIR/$OPENWRT_SERIES/$arch
	log "indexing $dest"
	rm -f "$dest/packages.adb"
	(
		cd "$dest"
		"$APK" mkndx --allow-untrusted \
			--sign-key "$KEYS_DIR/$KEY_NAME.priv" \
			--output packages.adb ./*.apk
	)
	# Verify the signature with only our public key trusted (--keys-dir must
	# be absolute, otherwise apk resolves it relative to --root).
	"$APK" --keys-dir "$KEYS_DIR" verify "$dest/packages.adb" >&2 ||
		die "signature check of $dest/packages.adb failed"
	(cd "$dest" && sha256sum ./*.apk packages.adb >SHA256SUMS)
done

# Minimal landing page for GitHub Pages.
{
	echo '<!doctype html><html lang="en"><head><meta charset="utf-8">'
	echo '<meta name="viewport" content="width=device-width,initial-scale=1">'
	echo '<title>tailscale-mini feed</title></head><body>'
	echo '<h1>tailscale-mini apk feed</h1>'
	echo '<p>Signed apk v3 feed for OpenWrt. Install on the router:</p><pre>'
	echo "wget -O /etc/apk/keys/$KEY_NAME $FEED_URL/public-key.pem"
	echo "echo $FEED_URL/$OPENWRT_SERIES/\$(cat /etc/apk/arch)/packages.adb \\"
	echo '  &gt;&gt; /etc/apk/repositories.d/customfeeds.list'
	echo 'apk update &amp;&amp; apk add tailscale-mini</pre><ul>'
	(cd "$OUTDIR" && find . -name '*.apk' -o -name packages.adb -o -name public-key.pem) |
		sed 's|^\./||' | sort | while read -r f; do
		echo "<li><a href=\"$f\">$f</a></li>"
	done
	echo '</ul></body></html>'
} >"$OUTDIR/index.html"

log "feed written to $OUTDIR"
