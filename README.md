# IPP OIDC for macOS

Lightweight macOS menu-bar companion app (Swift / SwiftUI) for remote CUPS and RFC 8011 IPP
servers secured with OAuth 2.0 / OIDC Bearer tokens.
Works with the same server configuration and `_ipp-oidc._tcp.` discovery protocol as
[ipp-oidc-android](https://github.com/CarsonF/ipp-oidc-android).

## Features

- **Zero-typing LAN discovery:** Browses `_ipp-oidc._tcp.` via Bonjour and shows servers with a
  public `https://` URL for one-click sign-in.
- **Native SSO & passkeys:** Discovers OIDC endpoints via RFC 9728
  (`/.well-known/oauth-protected-resource`) and `/.well-known/openid-configuration` (with RFC 8414
  fallback), then signs in with OAuth 2.0 Authorization Code + PKCE (`S256`) in
  `ASWebAuthenticationSession`.
- **Works in every Mac app (`⌘P`):** Runs a local `127.0.0.1` IPP proxy that injects fresh Bearer
  tokens (retrying once on HTTP 401) and syncs remote CUPS queues to local macOS printers via
  `lpadmin -m everywhere`.
- **Automatic queue sync & ink levels:** Discovers queues via `CUPS-Get-Printers` (with standalone
  `/ipp/print` fallback), shows live ink/supply bars and printer alerts in the menu bar, and
  removes only IPP OIDC-managed queues (`IPPOIDC_*`) on sign-out.
- **Background token keepalive:** Refreshes tokens proactively at 50% of refresh lifetime (clamped
  to 1 hour..14 days, or 7 days for opaque refresh tokens), checks on system wake, and posts a
  macOS notification if sign-in expires.
- **Automatic updates:** Uses Sparkle 2 with Ed25519-verified GitHub Releases (`appcast.xml`).

## Installing

1. Download the latest `IPP-OIDC-<version>.zip` from
   [Releases](https://github.com/CarsonF/ipp-oidc-macos/releases).
2. Unzip it and drag **IPP OIDC.app** into `/Applications`.
3. Open **IPP OIDC**.
   Because builds are ad-hoc signed (no Apple Developer ID), macOS will block the first launch;
   open **System Settings -> Privacy & Security**, scroll down, and click **Open Anyway** (one
   time only).
4. Click the printer icon in the menu bar, pick your discovered server (or enter its HTTPS URL),
   and click **Sign in**.
   Your printers appear automatically in macOS's standard Print dialog (`⌘P`) and keep working
   both at home and away.

Subsequent updates are verified via Sparkle's Ed25519 key and install automatically without
re-triggering Gatekeeper.

## Server requirements

Same as [ipp-oidc-android](https://github.com/CarsonF/ipp-oidc-android#server-requirements):

1. RFC 9728 metadata at `GET /.well-known/oauth-protected-resource` with `authorization_servers`
   (and optionally `client_id`).
2. Public PKCE OIDC client with redirect URI `ippoidc://oauth/callback` and `authorization_code` +
   `refresh_token` grants.
3. Reverse proxy validating `Authorization: Bearer <jwt>`, stripping `Authorization`, and
   forwarding IPP requests to CUPS (with `Host: localhost`) or an IPP server.
4. Optional Avahi/mDNS advertisement for `_ipp-oidc._tcp` with TXT record
   `url=https://print.example.com`.

## Building locally

On macOS 14+:

```sh
swift test
./Scripts/bundle_app.sh
```

The bundled app is written to `dist/IPP OIDC.app`.

## Releasing & Sparkle Ed25519 keys

GitHub Actions builds a universal (`arm64` + `x86_64`) ad-hoc signed `.app` on every `v*` tag.
To enable Sparkle auto-updates, configure one repository secret and one repository variable:

- Secret `SPARKLE_EDDSA_PRIVATE_KEY`: base64-encoded 32-byte Ed25519 seed
- Variable `SPARKLE_EDDSA_PUBLIC_KEY`: matching base64-encoded 32-byte Ed25519 public key

Generate a keypair with OpenSSL:

```sh
openssl genpkey -algorithm Ed25519 -outform DER -out /tmp/sparkle-priv.der
openssl pkey -inform der -in /tmp/sparkle-priv.der -pubout -outform der -out /tmp/sparkle-pub.der
tail -c 32 /tmp/sparkle-priv.der | base64   # -> SPARKLE_EDDSA_PRIVATE_KEY secret
tail -c 32 /tmp/sparkle-pub.der  | base64   # -> SPARKLE_EDDSA_PUBLIC_KEY variable
rm -f /tmp/sparkle-priv.der /tmp/sparkle-pub.der
```

Then push a tag:

```sh
git tag v0.1.0
git push origin v0.1.0
```
