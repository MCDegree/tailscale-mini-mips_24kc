#!/usr/bin/env bash
# Build the stripped-down combined tailscaled/tailscale binary for one arch
# from an official tailscale/tailscale release tag.
#
# Usage:
#   scripts/build-binary.sh <tailscale-version> <arch-id> <outdir>
#   scripts/build-binary.sh --list-arches          # enabled arch ids, one per line
#   scripts/build-binary.sh --arch-info <arch-id>  # KEY=value lines for one arch
#   scripts/build-binary.sh --go-version <tailscale-version>
#                                                  # Go version from that release's go.mod
#
#   <tailscale-version>  e.g. 1.106.7 (a leading "v" is accepted)
#   <arch-id>            id from config/arches.conf, e.g. mips_24kc
#   <outdir>             created if missing; receives:
#                          tailscaled        combined binary (argv[0] "tailscale" => CLI)
#                          SHA256SUMS        "sha256  tailscaled" (upserted)
#                          sizes.txt         "<file> <bytes> <what>" lines (upserted)
#                          build-info.json   version, commit, source sha256, go, tags, ...
#
# Steps: download https://github.com/tailscale/tailscale/archive/refs/tags/v<ver>.tar.gz
# (cached in $TS_WORK_DIR/dl), print + check its sha256, extract, check VERSION.txt,
# turn config/featuretags.conf into build tags using the release's own
# cmd/featuretags (unknown features dropped with a warning), then
#   go build -tags <tags> -trimpath -buildvcs=false \
#     -ldflags "-s -w -X tailscale.com/version.longStamp=.. -X ..shortStamp=.. -X ..gitCommitStamp=.." \
#     ./cmd/tailscaled
#
# Go toolchain: the official Go release named by the tag's go.mod "go" line
# (not Tailscale's ./tool/go fork; upstream builds fine with stock Go, and the
# fork only adds patches irrelevant for size/correctness here).
#
# Environment (all optional):
#   TS_GO_MODE       auto (default) | host | podman
#                    host:   use `go` from PATH (CI: actions/setup-go with
#                            go-version-file pointing at the release go.mod, or
#                            go-version from `--go-version`)
#                    podman: run go inside $TS_GO_IMAGE (no local Go needed)
#                    auto:   host if `go` is on PATH, else podman
#   TS_GO_IMAGE      default docker.io/library/golang:<go.mod version>
#   TS_CONTAINER     container CLI, default podman (docker also works)
#   TS_CONTAINER_MEMORY  --memory for the container, default 3g
#   TS_GO_PARALLEL   GOMAXPROCS and GOFLAGS=-p=N, default 2; 0 = no limit
#   TS_WORK_DIR      download/source/go caches, default <repo>/work
#   TS_SRC_SHA256    expected sha256 of the source tarball (fail on mismatch)
#   TS_FEATURETAGS_CONF / TS_ARCHES_CONF   alternative config files
#   TS_KEEP_EXTRA    comma list of features to keep in addition (measurements)
#   TS_OMIT_EXTRA    comma list of features to omit in addition (measurements)
#   TS_TAGS          raw build tag list, bypasses featuretags.conf;
#                    "none" = no tags at all (full upstream build)
#   TS_LONG_STAMP    version.longStamp, default <ver>-t<commit[0:9]>-mini
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
ARCHES_CONF=${TS_ARCHES_CONF:-$REPO_DIR/config/arches.conf}
FEATURETAGS_CONF=${TS_FEATURETAGS_CONF:-$REPO_DIR/config/featuretags.conf}
WORK_DIR=${TS_WORK_DIR:-$REPO_DIR/work}

log()  { printf '==> %s\n' "$*" >&2; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- arches ---
arch_lines() { sed -e 's/#.*$//' -e '/^[[:space:]]*$/d' "$ARCHES_CONF"; }

arch_info() {
	local line
	line=$(arch_lines | awk -v id="$1" '$1 == id { print; exit }')
	[ -n "$line" ] || die "arch '$1' not enabled in $ARCHES_CONF"
	# shellcheck disable=SC2086
	set -- $line
	[ $# -eq 6 ] || die "malformed line in $ARCHES_CONF: $line"
	printf 'ARCH_ID=%s\nGOARCH=%s\nGOVARIANT=%s\nOPENWRT_TARGET=%s\nOPENWRT_SUBTARGET=%s\nAPK_ARCH=%s\n' "$@"
}

# ------------------------------------------------------------ source tar ---
fetch_source() { # <version> -> sets SRC_DIR SRC_SHA256 SRC_COMMIT
	local ver=$1 tarball url
	mkdir -p "$WORK_DIR/dl" "$WORK_DIR/src"
	tarball="$WORK_DIR/dl/tailscale-$ver.tar.gz"
	url="https://github.com/tailscale/tailscale/archive/refs/tags/v$ver.tar.gz"
	if [ ! -s "$tarball" ]; then
		log "downloading $url"
		curl -fsSL --retry 3 -o "$tarball.part" "$url"
		mv "$tarball.part" "$tarball"
	fi
	SRC_SHA256=$(sha256sum "$tarball" | awk '{print $1}')
	log "source tarball sha256: $SRC_SHA256  (tailscale-$ver.tar.gz from $url)"
	if [ -n "${TS_SRC_SHA256:-}" ] && [ "$TS_SRC_SHA256" != "$SRC_SHA256" ]; then
		die "sha256 mismatch: expected $TS_SRC_SHA256"
	fi
	gzip -t "$tarball" || die "corrupt tarball $tarball"
	# GitHub archives carry the tagged commit id in the pax global header.
	SRC_COMMIT=$(python3 -I -c 'import sys,tarfile; print(tarfile.open(sys.argv[1]).pax_headers.get("comment",""))' "$tarball" 2>/dev/null || true)
	[[ "$SRC_COMMIT" =~ ^[0-9a-f]{40}$ ]] || { warn "could not read commit id from tarball"; SRC_COMMIT=""; }
	SRC_DIR="$WORK_DIR/src/tailscale-$ver"
	if [ ! -f "$SRC_DIR/.extracted-$SRC_SHA256" ]; then
		rm -rf "$SRC_DIR"
		tar -xzf "$tarball" -C "$WORK_DIR/src"
		[ -d "$SRC_DIR" ] || die "unexpected tarball layout (no tailscale-$ver/)"
		touch "$SRC_DIR/.extracted-$SRC_SHA256"
	fi
	local vtxt
	vtxt=$(tr -d '[:space:]' < "$SRC_DIR/VERSION.txt")
	[ "$vtxt" = "$ver" ] || die "VERSION.txt says '$vtxt', expected '$ver'"
}

go_mod_version() { awk '$1 == "go" { print $2; exit }' "$1/go.mod"; }

# ------------------------------------------------------------ go runner ---
# run_go <goos> <goarch> <govariant-env> <cmd...>   (cwd = source dir)
# Output paths must be given relative to $GO_OUT (the outdir as seen by go).
setup_go() {
	GO_VERSION=$(go_mod_version "$SRC_DIR")
	[ -n "$GO_VERSION" ] || die "no go version in go.mod"
	local mode=${TS_GO_MODE:-auto}
	if [ "$mode" = auto ]; then
		if command -v go >/dev/null 2>&1; then mode=host; else mode=podman; fi
	fi
	GO_MODE=$mode
	PAR=${TS_GO_PARALLEL:-2}
	case $GO_MODE in
	host)
		GO_OUT=$OUT_DIR
		log "using host Go: $(go version) (go.mod wants go$GO_VERSION)"
		;;
	podman)
		GO_OUT=/out
		GO_IMAGE=${TS_GO_IMAGE:-docker.io/library/golang:$GO_VERSION}
		CONTAINER=${TS_CONTAINER:-podman}
		mkdir -p "$WORK_DIR/go/build" "$WORK_DIR/go/mod"
		log "using $CONTAINER image $GO_IMAGE (memory ${TS_CONTAINER_MEMORY:-3g}, parallelism ${PAR})"
		;;
	*) die "TS_GO_MODE must be auto, host or podman" ;;
	esac
}

run_go() {
	local goos=$1 goarch=$2 variant=$3; shift 3
	local envs=(CGO_ENABLED=0 "GOOS=$goos" "GOARCH=$goarch")
	case $goarch in
	mips|mipsle|mips64|mips64le) envs+=("GOMIPS=$variant" "GOMIPS64=$variant") ;;
	arm) envs+=("GOARM=$variant") ;;
	esac
	if [ "$PAR" != 0 ]; then envs+=("GOMAXPROCS=$PAR" "GOFLAGS=-p=$PAR"); fi
	if [ "$GO_MODE" = host ]; then
		(cd "$SRC_DIR" && env "${envs[@]}" "$@")
	else
		local eargs=() e
		for e in "${envs[@]}" GOTOOLCHAIN=local GOCACHE=/gocache/build GOMODCACHE=/gocache/mod; do
			eargs+=(-e "$e")
		done
		"$CONTAINER" run --rm --pull=missing --memory "${TS_CONTAINER_MEMORY:-3g}" \
			--security-opt label=disable \
			-v "$SRC_DIR:/src" -v "$OUT_DIR:/out" -v "$WORK_DIR/go:/gocache" -w /src \
			"${eargs[@]}" "$GO_IMAGE" "$@"
	fi
}

# ------------------------------------------------------------ feature tags ---
compute_tags() {
	if [ -n "${TS_TAGS:-}" ]; then
		[ "$TS_TAGS" = none ] && TAGS="" || TAGS=$TS_TAGS
		log "TS_TAGS override: '${TAGS}'"
		return
	fi
	local known keep=() omit=() f kind
	known=$(run_go "" "" "" go run ./cmd/featuretags --list | awk -F: '{gsub(/ /,"",$1); print $1}')
	[ -n "$known" ] || die "cmd/featuretags --list returned nothing"
	is_known() { [ "$1" = cli ] || grep -qx -- "$1" <<<"$known"; }

	while read -r kind f; do
		case $kind in
		keep) keep+=("$f") ;;
		omit) omit+=("$f") ;;
		*) die "bad line in $FEATURETAGS_CONF: $kind $f" ;;
		esac
	done < <(sed -e 's/#.*$//' -e '/^[[:space:]]*$/d' "$FEATURETAGS_CONF" | awk '{print $1, $2}')

	local x
	IFS=, read -r -a x <<<"${TS_OMIT_EXTRA:-}"; omit+=("${x[@]}")
	IFS=, read -r -a x <<<"${TS_KEEP_EXTRA:-}"; keep+=("${x[@]}")

	local kk=() oo=()
	for f in "${keep[@]}"; do
		[ -n "$f" ] || continue
		if is_known "$f"; then kk+=("$f"); else warn "featuretags.conf: keep '$f' unknown to this release; ignored"; fi
	done
	for f in "${omit[@]}"; do
		[ -n "$f" ] || continue
		in_list "$f" "${kk[@]}" && continue # keep wins
		if is_known "$f"; then oo+=("$f"); else warn "featuretags.conf: omit '$f' unknown to this release; dropped"; fi
	done
	for f in $known; do
		if ! in_list "$f" "${kk[@]}" "${oo[@]}"; then
			warn "feature '$f' is new/unlisted in featuretags.conf; keeping it (review and add keep/omit)"
		fi
	done
	local addcsv rmcsv
	addcsv=$(IFS=,; echo "${kk[*]}")
	rmcsv=$(IFS=,; echo "${oo[*]}")
	# featuretags validates the dependency graph (refuses to omit a dependency of a kept feature).
	TAGS=$(run_go "" "" "" go run ./cmd/featuretags --add="$addcsv" --remove="$rmcsv")
	TAGS=$(tr -d '[:space:]' <<<"$TAGS")
	log "build tags: $TAGS"
}

in_list() { # <needle> <items...>
	local n=$1 i; shift
	for i in "$@"; do [ "$i" = "$n" ] && return 0; done
	return 1
}

upsert() { # <file> <key> <line>: replace the line whose 2nd/1st field is <key>
	local file=$1 key=$2 line=$3
	touch "$file"
	awk -v k="$key" '!($1 == k || $2 == k)' "$file" > "$file.tmp"
	printf '%s\n' "$line" >> "$file.tmp"
	mv "$file.tmp" "$file"
}

# ------------------------------------------------------------ main ---
case ${1:-} in
--list-arches) arch_lines | awk '{print $1}'; exit 0 ;;
--arch-info) [ $# -eq 2 ] || die "usage: $0 --arch-info <arch-id>"; arch_info "$2"; exit 0 ;;
--go-version)
	[ $# -eq 2 ] || die "usage: $0 --go-version <tailscale-version>"
	fetch_source "${2#v}"
	go_mod_version "$SRC_DIR"; exit 0 ;;
-h|--help|"") sed -n '2,/^set -euo/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
esac
[ $# -eq 3 ] || die "usage: $0 <tailscale-version> <arch-id> <outdir>"

VERSION=${1#v}
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version must look like 1.106.7"
ARCH_INFO=$(arch_info "$2")
ARCH_ID=$(sed -n 's/^ARCH_ID=//p' <<<"$ARCH_INFO")
GOARCH=$(sed -n 's/^GOARCH=//p' <<<"$ARCH_INFO")
GOVARIANT=$(sed -n 's/^GOVARIANT=//p' <<<"$ARCH_INFO")
mkdir -p "$3"
OUT_DIR=$(cd "$3" && pwd)

fetch_source "$VERSION"
setup_go
compute_tags

LONG_STAMP=${TS_LONG_STAMP:-$VERSION${SRC_COMMIT:+-t${SRC_COMMIT:0:9}}-mini}
LDFLAGS="-s -w -X tailscale.com/version.longStamp=$LONG_STAMP -X tailscale.com/version.shortStamp=$VERSION"
[ -n "$SRC_COMMIT" ] && LDFLAGS="$LDFLAGS -X tailscale.com/version.gitCommitStamp=$SRC_COMMIT"

log "building tailscaled $LONG_STAMP for $ARCH_ID (GOARCH=$GOARCH variant=$GOVARIANT)"
rm -f "$OUT_DIR/tailscaled"
start=$(date +%s)
run_go linux "$GOARCH" "$GOVARIANT" go build ${TAGS:+-tags="$TAGS"} -trimpath -buildvcs=false \
	-ldflags "$LDFLAGS" -o "$GO_OUT/tailscaled" ./cmd/tailscaled
GO_USED=$(run_go "" "" "" go env GOVERSION)
log "built in $(( $(date +%s) - start ))s with $GO_USED"

BIN="$OUT_DIR/tailscaled"
[ -s "$BIN" ] || die "build produced no binary"
SIZE=$(stat -c %s "$BIN")
SHA=$(sha256sum "$BIN" | awk '{print $1}')
upsert "$OUT_DIR/SHA256SUMS" tailscaled "$SHA  tailscaled"
upsert "$OUT_DIR/sizes.txt" tailscaled "tailscaled $SIZE unpacked-binary"
upsert "$OUT_DIR/sizes.txt" tailscaled.xz "tailscaled.xz $(xz -9e -T1 -c "$BIN" | wc -c) xz-9e-of-binary"

python3 -I - "$OUT_DIR/build-info.json" <<EOF
import json, sys
json.dump({
  "tailscale_version": "$VERSION",
  "long_stamp": "$LONG_STAMP",
  "source_url": "https://github.com/tailscale/tailscale/archive/refs/tags/v$VERSION.tar.gz",
  "source_sha256": "$SRC_SHA256",
  "source_commit": "$SRC_COMMIT",
  "go": "$GO_USED",
  "go_mode": "$GO_MODE",
  "arch": "$ARCH_ID", "goarch": "$GOARCH", "govariant": "$GOVARIANT",
  "tags": "$TAGS",
  "ldflags": "$LDFLAGS",
  "size": $SIZE,
  "sha256": "$SHA",
}, open(sys.argv[1], "w"), indent=2)
EOF
log "OK: $BIN  $SIZE bytes  sha256 $SHA"
