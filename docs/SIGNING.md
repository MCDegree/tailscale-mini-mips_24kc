# Feed signing

OpenWrt 25.12 uses **apk v3** (apk-tools 3.0.x). Each repository has one
index, `packages.adb`, signed with an **ECDSA P-256** key. The index records
the sha256 of every `.apk`, so the `.apk` files themselves are not signed:
apk trusts a package because its hash is listed in an index whose signature
it can verify against a public key in `/etc/apk/keys/`.

This is the same model as the official OpenWrt feeds and as
[GuNanOvO/openwrt-tailscale](https://github.com/GuNanOvO/openwrt-tailscale),
which this project borrows its `apk mkndx --sign-key` step from.

## How the feed is built

`scripts/build-package.sh` runs the official OpenWrt SDK
(`make package/tailscale-mini/compile`); the SDK's `apk mkpkg` produces
`tailscale-mini-<version>-r<N>.apk`. `scripts/make-feed.sh` then runs the
SDK's host apk (`staging_dir/host/bin/apk`, apk-tools 3.0.5 in 25.12.6):

```sh
apk mkndx --allow-untrusted --sign-key private-key.pem \
    --output packages.adb ./*.apk
apk --keys-dir /abs/dir/with/public-key verify packages.adb   # must print "OK"
```

(`--keys-dir` must be an absolute path; apk resolves relative ones against
`--root`.)

Published layout (GitHub Pages, `gh-pages` branch):

```
https://mcdegree.github.io/tailscale-mini-mips_24kc/
  public-key.pem
  index.html
  25.12/<apk-arch>/packages.adb       # e.g. 25.12/mips_24kc/packages.adb
  25.12/<apk-arch>/tailscale-mini-<version>-r<N>.apk   # newest + one previous
  25.12/<apk-arch>/SHA256SUMS
```

The previous version stays in the feed for rollback
(`apk add tailscale-mini=<old-version>-r<N>`).

## One-time setup (maintainer)

1. Generate the key pair, **outside the repository**:

   ```sh
   umask 077
   openssl ecparam -name prime256v1 -genkey -noout -out tailscale-mini-private.pem
   openssl ec -in tailscale-mini-private.pem -pubout -out tailscale-mini.pem
   ```

2. Store the private key as the repository secret **`APK_SIGN_KEY`**, as the
   raw PEM text (including the `-----BEGIN EC PRIVATE KEY-----` lines):

   ```sh
   gh secret set APK_SIGN_KEY < tailscale-mini-private.pem
   ```

   (A base64-encoded PEM is accepted too; the workflow decodes it if the value
   does not contain `-----BEGIN`.) Keep an offline backup of the private key;
   losing it means every router has to install a new public key.

3. Commit the public key as `keys/tailscale-mini.pem`. The publish job refuses
   to publish if the secret does not match this file. Note: the repository's
   `.gitignore` ignores `*.pem`, so either add `!keys/*.pem` to it or use
   `git add -f keys/tailscale-mini.pem`.

4. Enable GitHub Pages: Settings → Pages → Deploy from branch → `gh-pages` /
   root. The publish job (re)creates that branch as a single orphan commit on
   every release, so the branch never accumulates old binaries.

Only the `publish` job in `.github/workflows/build.yml` receives the secret;
it runs on `main` only, never for pull requests.

## Router setup (OpenWrt 25.12)

```sh
# 1. trust the feed key (the file name is free, the .pem suffix is required)
wget -O /etc/apk/keys/tailscale-mini.pem \
    https://mcdegree.github.io/tailscale-mini-mips_24kc/public-key.pem

# 2. add the feed (customfeeds.list is the file reserved for user feeds;
#    distfeeds.list is overwritten by sysupgrade/base-files)
echo "https://mcdegree.github.io/tailscale-mini-mips_24kc/25.12/$(cat /etc/apk/arch)/packages.adb" \
    >> /etc/apk/repositories.d/customfeeds.list

# 3. install
apk update
apk add tailscale-mini
```

Verify the downloaded key against the one committed in the repository
(`keys/tailscale-mini.pem`) before trusting it, e.g. compare
`sha256sum /etc/apk/keys/tailscale-mini.pem` with the value shown on GitHub.

If the key is missing or wrong, `apk update` prints
`UNTRUSTED signature` for the feed and ignores it — nothing is installed.

## Key rotation

1. Generate a new pair, commit the new public key next to the old one
   (e.g. `keys/tailscale-mini-2.pem`), tell users to install it.
2. Later, switch `APK_SIGN_KEY` and the file the publish job compares against.
3. Users can delete the old key from `/etc/apk/keys/`.

## Testing locally

Use a throwaway key that never enters the repository:

```sh
openssl ecparam -name prime256v1 -genkey -noout -out /tmp/test-key.pem
scripts/make-feed.sh dist/mips_24kc /tmp/test-key.pem dist/feed
```
