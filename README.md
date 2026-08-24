# HerdrRemote

[**English**](README.md) ｜ [繁體中文](README.zh-TW.md)

Drive the coding agents running on your Mac — from your iPhone.

[herdr](https://herdr.dev) organises terminals into workspaces, tabs and panes,
and recognises the coding agent living inside each pane (Claude Code, Codex,
grok…). This app connects to that Mac over SSH so you can watch an agent's
live screen, answer its questions, and cycle its permission mode from your
phone.

The point is **answering an agent that's waiting on you while you're away from
the desk** — not writing code on a phone.

From the phone you can:

- See every agent across all workspaces with its status
  (blocked / working / done / idle), with a haptic nudge the moment one starts
  waiting for you
- Open any pane, watch it live, and scroll back through the conversation
- Reply in CJK using the system IME (Bopomofo, Pinyin, …), or drop in a common
  slash command from the phrase menu
- Send arrow keys, `Esc`, `Tab`, `Enter`, `^C` and `Shift+Tab` to the agent's TUI

**This is not a general-purpose SSH terminal.** There is no shell, you cannot
run arbitrary commands, and you can only drive agents that already exist inside
herdr. If you want an SSH client on your phone, Blink or Termius are the right
tools.

> **A personal, experimental MVP.** Built for my own convenience, deliberately
> small, and never security-audited. You will be putting a private key that can
> log into your own Mac onto a phone — read [Security](#security) before you
> decide.

---

## What you need

| | |
|---|---|
| A Mac (the remote one) | Running `herdr` **0.8+** (protocol 19) and sshd |
| Network | The phone must reach that Mac's port 22. **Tailscale is optional** — see below |
| An SSH key | One ed25519 key |
| A Mac (to build) + Xcode 16 or later | **There is no prebuilt binary to download** |
| XcodeGen | `brew install xcodegen` — the `.xcodeproj` is generated, not committed |
| iPhone | iOS 18.0 or later |

The build machine can be the remote machine.

### Networking: do I need Tailscale?

**No.** The app speaks plain SSH. It connects to whatever string you put in
`HERDR_HOST` — a Tailscale MagicDNS name, a LAN IP, a `.local` name, a public
domain; the code is identical either way. The SSH key has nothing to do with
Tailscale either.

All that's actually required is: **the phone can reach that Mac on port 22**,
and **your public key is in `authorized_keys`**.

| Approach | Verdict |
|---|---|
| **Same Wi-Fi** | ✅ Works, nothing to install. Put the Mac's LAN IP or `your-mac.local` in `HERDR_HOST`.<br>**Catch**: useless once you leave; DHCP may hand out a new IP, and `.local` is blocked on some networks |
| **[Tailscale](https://tailscale.com) or another WireGuard-style mesh** | ✅ Recommended — reasons below |
| **Router port forwarding + public IP/DDNS** | ⚠️ Possible, but **you're putting sshd on the open internet** and will start collecting brute-force attempts immediately |

**Why Tailscale is recommended**, concretely:

1. **No inbound port is opened at all.** Your sshd is only visible inside that
   private network — as far as the public internet is concerned, port 22 on
   that Mac does not exist. That's a difference in kind from port forwarding,
   not a difference in degree.
2. **The address is a stable name, not a changing IP.** A MagicDNS name
   (`your-mac.tailnet-name.ts.net`) follows the device regardless of which
   network it joins — and `HERDR_HOST` is **baked in at build time**, so every
   address change would otherwise mean a rebuild.
3. **It behaves the same everywhere.** Home, office, cellular, someone else's
   Wi-Fi: no settings to change, and no "connect the VPN first, then SSH".

In other words, it's recommended not because the app needs it, but because the
other two options each carry a cost that's hard to accept: Wi-Fi dies the
moment you walk out, and port forwarding hands sshd to the entire world.

**Rule of thumb**: only ever used at home or the office → same Wi-Fi is fine.
Want it while you're out → use a mesh VPN.

### Toolchain: Xcode

You need **Xcode 16 or later** (the project uses Swift 6.0, deployment target
iOS 18.0). Install it from the Mac App Store or
[developer.apple.com/download](https://developer.apple.com/download/all/).
Three steps are easy to miss afterwards:

```bash
# 1) Point the command line tools at Xcode instead of Command Line Tools
sudo xcode-select -s /Applications/Xcode.app

# 2) Since Xcode 16, simulator runtimes are downloaded separately
xcodebuild -downloadPlatform iOS

# 3) [Xcode 26+] The Metal Toolchain was also split out into an optional
#    component (~688 MB, no sudo needed). SwiftTerm ships a .metal shader,
#    so without it neither simulator nor device builds compile.
#    Built into Xcode 16/17 — skip this there.
xcodebuild -downloadComponent MetalToolchain
```

Step 3 catches people out because the failure is misleading: you get
`** TEST FAILED **` but **no test counts anywhere** — nothing ran, the build
itself died.

Budget roughly **40 GB** of disk for Xcode plus a simulator runtime.

### Apple Developer account: the free one is enough

This app **does not need a paid membership**. It uses none of the capabilities
that require one (no push notifications, App Groups, CloudKit or Sign in with
Apple) — only Face ID and default Keychain access.

|  | Free Apple ID | Paid membership (US$99/yr) |
|---|---|---|
| Simulator | ✅ **no sign-in at all** | ✅ |
| Install on your own iPhone | ✅ | ✅ |
| **Provisioning lifetime** | **7 days**, after which the app won't launch and must be reinstalled from Xcode | ~1 year |
| **Self-signed apps installed at once** | **3 max** | 100 devices per device type per year |
| TestFlight / handing it to someone else | ❌ | ✅ |

The 7 days are counted from **the build**, not from the install. When it
expires the app just quits instantly on launch, with no error message.
App data (the private key in the Keychain, the pinned host key, collapse state)
**survives** re-signing, so you don't re-import the key.

**The real barrier isn't the account — it's that you need a Mac to build.**

---

## Setup

### 1. On the remote Mac

```bash
brew install herdr
herdr status                      # server: running

# System Settings → General → Sharing → Remote Login, turn it on
sudo systemsetup -getremotelogin  # Remote Login: On

which herdr                       # note this absolute path, you'll need it
```

Also note **which address the phone will use to reach this machine**
(see [Networking](#networking-do-i-need-tailscale)): a LAN IP or `.local` on the
same Wi-Fi, a MagicDNS name with Tailscale.

### 2. SSH key

Generate it on the **build machine** and push the public half to the remote:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/herdr_ios -N '' -C 'herdr ios app'
ssh-copy-id -i ~/.ssh/herdr_ios.pub <user>@<host>
chmod 600 ~/.ssh/herdr_ios
```

**Use a dedicated key, not your everyday `id_ed25519`** — if the phone is lost
you only revoke this one.

`-N ''` means **no passphrase**. That's required (the app can't decrypt an
encrypted key); the cost is that the copy on your build machine's disk is
plaintext, so keep it `600` and out of any cloud-synced folder.

> **Right now this key can open an arbitrary shell on your Mac.** After you
> clone in step 4, the repo ships a script that restricts it to "herdr only" —
> see [Restricting what this key can do](#recommended-restrict-what-this-key-can-do-remotely).
> **Do the step 3 preflight first, then harden** (the preflight command has to
> change afterwards; that section explains how).

### 3. Preflight: prove the whole chain works

**Don't skip this.** Before you touch Xcode at all, one command verifies four
things at once: network, SSH, key, herdr path. It is exactly what the app does
first:

```bash
ssh -i ~/.ssh/herdr_ios <user>@<host> '<absolute path to herdr> api snapshot' | head -c 200
```

Seeing `{"id":"cli:api:snapshot","result":{"snapshot":{...` means you're done.

(What the app actually sends has every argument single-quoted —
`'/opt/homebrew/bin/herdr' 'api' 'snapshot'`. **To a normal sshd the two forms
are equivalent**, which is why the easier one is used here. But **they stop
being equivalent once you harden** — the wrapper only accepts the quoted form,
and that section gives you the matching re-check.)

| Failure | Meaning |
|---|---|
| `Permission denied (publickey)` | The public key never made it into `authorized_keys`; back to step 2 |
| `command not found` | Wrong herdr path. **It must be absolute** — SSH's non-interactive shell doesn't read `.zshrc`, so Homebrew's directory isn't on `PATH` |
| Connection timeout | The address isn't reachable. On the same Wi-Fi, check both machines really are on the same subnet; on Tailscale, run `tailscale status` on both |
| `Connection refused` | Remote Login isn't enabled on the remote Mac |

### 4. Build

```bash
brew install xcodegen
git clone https://github.com/leescot/herdr-remote-ios
cd herdr-remote-ios

cp Config/Local.example.xcconfig Config/Local.xcconfig
$EDITOR Config/Local.xcconfig     # fill in what you gathered in steps 1 and 2

xcodegen generate
```

`Config/Local.xcconfig` is gitignored and never committed. Anything you leave
out falls back to the defaults in `Config/Base.xcconfig`.

| Setting | Meaning |
|---|---|
| `HERDR_HOST` | The Mac running herdr |
| `HERDR_USERNAME` | Your account on that Mac |
| `HERDR_BINARY_PATH` | The output of `which herdr` from step 1 — **absolute** |
| `DEVELOPMENT_TEAM` | Your Apple signing team ID. Can be empty for simulator-only |
| `BUNDLE_ID_PREFIX` | **Must be changed.** Bundle IDs are globally unique across Apple's ecosystem |

> Re-run `xcodegen generate` after every `git pull`, and after every change to
> `project.yml` or `Config/*.xcconfig`. The `.xcodeproj` is generated and not
> committed.

### 5. Run the tests

```bash
xcrun simctl list devices available | grep iPhone   # pick one you actually have

xcodebuild test -scheme HerdrRemote \
  -destination 'platform=iOS Simulator,name=<one from the line above>' \
  -skipPackagePluginValidation
```

**Expect `0 failures`, and `skipped` to be exactly 2.**

Those 2 skips are the integration tests that need a real host
(`SSHTransportIntegrationTests`); they `XCTSkip` themselves when the
environment variables aren't set. (If you do set `HERDR_INTEGRATION_*` and run
them for real, skips will be 0 — that's fine too.)

**More than 2 skips means signing isn't set up** — `KeychainStoreTests` gets
skipped wholesale for lack of an entitlement, which means the security layer
wasn't tested at all. This is the one place in the project where tests can pass
without testing anything, which is why the criterion is the skip count rather
than the total (the total grows as tests are added).

> ### ⚠️ Never add `CODE_SIGNING_ALLOWED=NO`
>
> It makes builds faster, and it happens to make them succeed before signing is
> configured — which is exactly why it's tempting. With it,
> `KeychainStoreTests` is **silently skipped in its entirety** for lack of an
> entitlement, while the output still reads `** TEST SUCCEEDED **`.
> This is the only place in the project where a time-saving flag makes the
> tests lie.

### 6. Install on the iPhone

Before plugging anything in, confirm signing works:

```bash
xcodebuild build -scheme HerdrRemote \
  -destination 'generic/platform=iOS' -skipPackagePluginValidation
```

Once you see `** BUILD SUCCEEDED **`:

1. Plug in the phone → pick it in Xcode's device menu → `⌘R`
2. On the phone: **Settings → General → VPN & Device Management → trust the
   developer certificate** (required the first time)
3. Make sure the phone can reach the address you noted in step 1 (with
   Tailscale, the phone needs to be signed into the same tailnet)

### 7. First launch: import the private key

The app asks you to paste the **private** key (`~/.ssh/herdr_ios` from step 2 —
not the `.pub`). It goes into the Keychain, and every connection afterwards
unlocks it with Face ID.

The cleanest route is Universal Clipboard (same Apple ID on Mac and iPhone,
Bluetooth and Wi-Fi on):

```bash
cat ~/.ssh/herdr_ios | pbcopy
```

Then paste it on the import screen.

**Do not move the private key through email, chat apps or cloud notes.**

After pasting into the app, **clear the clipboard** (copying any unrelated text
on the Mac is enough) — Universal Clipboard syncs to every device on your Apple
ID, and there's no reason to leave a private key sitting there.

Check that both fences survived the paste:

```
-----BEGIN OPENSSH PRIVATE KEY-----
...
-----END OPENSSH PRIVATE KEY-----
```

A private key is base64, so autocorrect touching it produces an invalid key
whose only symptom is "authentication failed" — very hard to spot. The import
screen already disables autocorrect and autocapitalisation and restricts the
keyboard to ASCII, but checking the fences costs nothing.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `cannot execute tool 'metal' due to missing Metal Toolchain` | Xcode 26 split the Metal Toolchain into an optional component, and SwiftTerm ships a `.metal` shader | `xcodebuild -downloadComponent MetalToolchain` (688 MB, no sudo) |
| `** TEST FAILED **` but no test counts anywhere | The build failed; no test ever ran | Scroll up for `error:` — usually the row above |
| `xcodebuild requires Xcode, but active developer directory is a command line tools instance` | `xcode-select` points at CLT | `sudo xcode-select -s /Applications/Xcode.app`, or prefix commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` |
| `No signing certificate "iOS Development" found` | The certificate's private key lives in your Keychain and doesn't travel with git | Xcode → Settings → Accounts → Manage Certificates → `+` → Apple Development |
| More than 2 skipped tests | Signing isn't set up, so the Keychain tests were skipped wholesale | See the row above; check you didn't add `CODE_SIGNING_ALLOWED=NO` |
| Simulator destination not found | Different Xcode version, that model doesn't exist | `xcrun simctl list devices available` |
| App shows "connection to the Mac was lost" | The SSH connection was reaped while idle | Tap **Reconnect** under the error, or pull to refresh |
| Authentication fails though the key looks fine | Autocorrect mangled it during paste | Paste again, check the fences |
| Connection refused with a host key changed message | That Mac was reinstalled or sshd regenerated its keys (**or there really is someone in the middle**) | First verify the fingerprint on the Mac with `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`, then use **Settings → Forget this host's host key** |
| App quits instantly on launch, no error | **Free Apple ID provisioning expired after 7 days** (counted from the build) | Plug in, open Xcode, `⌘R`. The Keychain key survives — no need to re-import |
| Xcode says the device is full | A free account allows 3 self-signed apps at once | Delete another self-signed app from the phone |
| The Team you set in Xcode's UI is gone the next day | `xcodegen generate` overwrites the whole `.xcodeproj` | Put it in `Config/Local.xcconfig` |

Checking a signing certificate's team ID (**the parenthesised value is not the
team ID — `OU` is**):

```bash
security find-identity -v -p codesigning
security find-certificate -c "Apple Development: <your name> (XXXXXXXXXX)" -p \
  | openssl x509 -noout -subject          # look at OU=
```

---

## Code layout

```
HerdrRemote/
  App/          entry point, connection setup, root navigation, config (reads Info.plist)
  Protocol/     herdr's wire format: NDJSON framing, key encoding, snapshot parsing
  Transport/    SSH (swift-nio-ssh), control channel, polling, error presentation
  Security/     Keychain, Face ID gate, OpenSSH key parsing, host key TOFU
  Session/      agent list, status presentation, workspace collapsing
  Terminal/     terminal screen, key toolbar, prompt field, scroll gestures
```

Useful entry points:

- **What's on the key toolbar and why**: `Terminal/KeyBarCatalog.swift`
  (pure data plus policy functions; layout lives in `KeyBar.swift`)
- **What bytes actually go out**: `Protocol/InputEncoder.swift`
- **How connections are established and re-established**:
  `App/HerdrRemoteApp.swift` and `Transport/SSHTransport.swift`

**Read [`docs/DECISIONS.md`](docs/DECISIONS.md) before changing anything.** It
records every decision and its reasoning, including several pieces of code that
look redundant but break things silently when removed — why submitting sends
the text and the Enter as two separate messages, why the terminal foreground is
set to `#E5E5E5` by hand, why the arrow keys are laid out as an inverted T.

---

## Security

**The transport is already encrypted** — it is SSH (`swift-nio-ssh`),
end-to-end, with no home-grown cryptography anywhere. Wrapping another layer
around it is unnecessary and not recommended.

What actually deserves attention is how the key is stored and what it is
allowed to do.

### Where things stand

| Area | State |
|---|---|
| Keychain | `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` — never syncs to iCloud Keychain, never enters device backups, unreadable while locked |
| Logging | The app contains no `print` / `NSLog` / `os_log` at all, so the key cannot end up in a log |
| Error messages | Never contain key material or host key content (there are tests for this) |
| Host key | TOFU pinning; on mismatch the stored fingerprint is **never overwritten** |
| App switcher snapshot | Masked at `.inactive` — waiting for `.background` is too late, the system has already taken the snapshot |

### Known weaknesses

- **Face ID is an app-level gate, not enforced by the Keychain.** The item
  carries no `SecAccessControl`, so `SecItemCopyMatching` returns the key
  without any biometric check. That's safe while the phone is locked
  (`WhenUnlocked` covers it), but **an attacker who can run code in the app's
  context — a jailbroken device, say — can bypass Face ID**.
- **The private key sits in memory as a plaintext `String` for up to five
  minutes** (`CredentialsCache` — a deliberate trade: without it, a flaky
  network makes Face ID prompt three times in a row). Once a connection is up,
  `SSHTransport` holds another copy until that connection ends.
- **The host key fingerprint lives in `UserDefaults`.** The fingerprint itself
  isn't secret. **Changing** it does not make the app trust a man in the
  middle — that takes the mismatch branch and refuses to connect. The real
  attack surface is **deleting** it (the next connection looks like a first
  one, and TOFU trusts it), and the **first connection** itself, which is
  inherent to TOFU: there is nothing to compare against.

  **Settings → Forget this host's host key** is exactly that deletion, which is
  why it sits behind a confirmation dialog that spells out the consequence.
  **Only use it when you know that Mac was reinstalled or sshd's keys were
  rotated.**

### Recommended: restrict what this key can do remotely

**This is the highest-value hardening available, and it needs no app changes.**

The app does exactly two things (`herdr api snapshot` and
`herdr terminal session control`), wants no PTY and no port forwarding. So the
key can be restricted on the Mac to "herdr only" — even if the phone is lost
and the key leaks in full, the attacker **cannot get a shell**.

[`tools/herdr-only-shell.sh`](tools/herdr-only-shell.sh) exists for this:

```bash
# on the Mac running herdr
install -m 755 tools/herdr-only-shell.sh ~/.ssh/herdr-only-shell.sh
$EDITOR ~/.ssh/herdr-only-shell.sh      # set HERDR to the output of `which herdr`
```

Then, in `~/.ssh/authorized_keys`, prefix **only this one key's line**:

```
restrict,command="/Users/you/.ssh/herdr-only-shell.sh" ssh-ed25519 AAAA... herdr ios app
```

`restrict` disables port forwarding, agent forwarding, PTY allocation and X11 —
none of which this app uses. `command=` means the key **runs that wrapper no
matter what is sent**.

**Always re-verify after installing it.** The friendlier form from step 3 is now
rejected (the wrapper only accepts the form the app really sends, with each
argument individually quoted), so use this instead:

```bash
ssh -i ~/.ssh/herdr_ios <user>@<host> \
  "'<absolute path to herdr>' 'api' 'snapshot'" | head -c 200
```

- **JSON comes back** → hardening is live and hasn't blocked what the app needs
- **`herdr-only-shell: rejected …`** → `HERDR` in the script doesn't match
  `HERDR_BINARY_PATH` in your `Config/Local.xcconfig`; they must be identical
- **No output at all** → the `command=` path is wrong, or the script isn't
  executable (`chmod 755`)

Incidentally, this re-check **is** the first thing the app does on launch, so if
it passes, the app will connect.

The wrapper applies three checks: a character allowlist (excluding `;`, `|`,
`&`, `$`, backticks, newlines and everything else that can chain a command), a
requirement that the call target the herdr binary itself, and an allowlist of
just those two subcommands. It was tested against semicolon chaining,
backticks, `$()`, pipes, `&&`, newline injection, substituting a different
binary, and herdr's own dangerous subcommands (`server stop`, `pane close`).

**What it does not stop:**

- **Whatever those two herdr subcommands can do.** Someone with the key can
  still read the contents of every pane, send arbitrary keys to a running
  agent, and `--takeover` any pane.
- **Arguments after `terminal session control` are not validated individually**
  — the third check only matches a prefix, so any flag made of allowed
  characters gets through. That's herdr's CLI surface rather than a shell
  escape, but if herdr ever gains a dangerous flag, this wrapper won't catch it.

It downgrades "full shell access" to "herdr access". It does **not** reduce the
risk to zero.

### Two more things worth doing

1. **Use a dedicated key**, never your everyday `id_ed25519`. If the phone is
   lost, you revoke exactly one thing.
2. **Keep auto-lock and Face ID on.** Every Keychain protection above rests on
   the device actually being locked.

---

## Limitations

### Deliberate design choices

These aren't unfinished — they were considered and decided against:

- **The terminal is read-only and takes no keyboard**; all input goes through a
  native `TextField` and a key toolbar. This works around SwiftTerm's CJK input
  method bugs ([#170](https://github.com/migueldeicaza/SwiftTerm/issues/170),
  [#561](https://github.com/migueldeicaza/SwiftTerm/issues/561)) — CJK input
  behaves correctly in a native `TextField` and does not inside the terminal.
  **This is the premise the whole app is built on.**
- **One host, fixed at build time**, not a switchable list inside the app.
- **Host key TOFU pinning**, refusing any mismatch. You are never asked at
  connect time whether to accept a new fingerprint — at that moment you have no
  way to tell a rotated host key from a man in the middle. If the Mac really was
  reinstalled, use **Settings → Forget this host's host key**.

### Not implemented

- **You can't insert text into the middle of the remote input line.** You can
  delete (`⌫`) and retype the whole line, but there's no "insert without
  executing" path
- **Newlines in a multi-line prompt collapse to single spaces.** A `\n` inside
  one `terminal.input` is treated as multiple Enters by the remote end, which
  would split one message into several commands
- **You can't create panes or start new agents**, only drive existing ones
- Entering a pane resizes the remote pane to the phone's dimensions (restored on
  exit), so that pane temporarily narrows on the Mac
- Backgrounding for more than five minutes drops the connection and returns to
  the list

---

## Licence

MIT — see [LICENSE](LICENSE).

Dependencies: [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT),
[swift-nio-ssh](https://github.com/apple/swift-nio-ssh) (Apache-2.0),
[swift-nio](https://github.com/apple/swift-nio) (Apache-2.0).
