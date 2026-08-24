# Security

[**English**](SECURITY.md) ｜ [繁體中文](SECURITY.zh-TW.md)

This is a **personal, experimental MVP**. It has never been security-audited.

Using it means putting a **private key that can log into your own Mac** onto an
iPhone. Before deciding whether to use it, read
[the Security section of the README](README.md#security) — it lists the
protections currently in place, **three known weaknesses**, and one
high-value hardening step (using an `authorized_keys` forced command to
restrict that key to "herdr only").

## Reporting

Open an issue.

**Never paste any of the following into an issue, PR, discussion or
screenshot:**

- Private key material (anything starting with `-----BEGIN ... PRIVATE KEY-----`)
- Your hostname, Tailscale address or tailnet name
- Host key fingerprints
- Screenshots containing agent output — those usually show your project paths
  and what you're working on

Placeholders like `example.ts.net` and `w1:p1` are enough to describe a problem.

## Scope

**In scope** — please report these:

- Any path by which the app leaks the private key (logs, error messages,
  backups, screenshots, the clipboard)
- Ways to bypass host key pinning (TOFU)
- Ways to bypass `tools/herdr-only-shell.sh`
- Anything that escalates "has the phone" into "has a shell on the Mac"

**Out of scope:**

- Issues in herdr itself — report those to [herdr](https://herdr.dev)
- Issues in SwiftTerm or swift-nio-ssh — report those upstream
- "The Keychain can be read on a jailbroken device" — documented in the README
  as a known and deliberately accepted limitation
- "Whoever holds the key can drive herdr" — that is the feature; the hardening
  script narrowing it to exactly that is the intended outcome
