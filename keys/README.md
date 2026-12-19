# keys/

Public keys only. **Never commit a private key here.**

- `tailscale-mini.pem` — ECDSA P-256 public key that verifies the feed index
  (`packages.adb`). Routers install it as `/etc/apk/keys/tailscale-mini.pem`.
  The publish job checks that the `APK_SIGN_KEY` secret matches this file.

The file is not present until the maintainer generates the key pair; see
[docs/SIGNING.md](../docs/SIGNING.md). The repository `.gitignore` ignores
`*.pem`, so add it with `git add -f keys/tailscale-mini.pem` (or add a
`!keys/*.pem` exception).
