# YKBar

Native macOS companion app for YubiKeys. YKBar monitors hardware touch requests and alerts you with a floating Liquid Glass HUD, optional screen-edge glow, and sound, while tracking your connected keys in the menu bar.

Requires macOS 26.0 or later on Apple Silicon or Intel.

## What it does

- **Direct FIDO2 and U2F detection.** Opens `IOHIDManager` passively on Yubico's FIDO interface (`0x1050` / `0xF1D0`) to read `CTAPHID KEEPALIVE` `UPNEEDED` packets for non-seizing callers (such as browsers) and watches `IOServiceAddInterestNotification` seize/release events on the matched YubiKey service for exclusive `libfido2` callers (such as OpenSSH `ssh-sk-helper` and `ssh-keygen`). Never writes to the HID channel.
- **OpenPGP and CCID detection.** Watches `CryptoTokenKit` `usbsmartcardreaderd` debug logs for `Time extension received` and `Card response received`.
- **Requester attribution.** Reads the client PID from IORegistry (`IOUserClientCreator`) or `S.gpg-agent` sockets and walks its parent chain to show the SSH destination, git repository and commit subject, browser name, or parent AI agent (Claude Code, Codex, Antigravity, T3 Code, Gemini CLI, Cursor, OpenCode, Aider, Pi).
- **Attention-grabbing HUD.** Floating Liquid Glass card under the notch, top-right, or center of the active display or all displays. Shows an elapsed timer, turns green with a checkmark when touched, dismisses on click or right swipe, and stays hidden from screen shares by default.
- **Connected keys in the menu bar.** Reads serial number, firmware version, form factor, and enabled applications once on attach via `CryptoTokenKit` (`GET_DEVICE_INFO`), lets you assign persistent nicknames per serial, and keeps a history of the last 30 touch events.
- **Native Settings and Launch at Login.** Configure HUD position, size, display scope, screen-edge glow, alert sound with repeat reminders, OpenPGP monitoring, key nicknames, and `SMAppService` login startup.

## Build and install

```sh
make test      # run YKBarCore unit tests
make app       # build and sign build/YKBarDev.app
make run       # build and launch YKBarDev.app
make install   # build, sign, and copy YKBar.app to /Applications
make release   # build, sign, zip, tag, and upload a GitHub Release
make icon      # regenerate Support/AppIcon.icns and docs/images/icon.png
```

`Makefile` signs with your `Developer ID Application` identity if present, falling back to `Apple Development` or ad-hoc signing. Pass `NOTARY=<keychain-profile>` to `make release` to notarize and staple the release bundle. `Support/YKBar.entitlements` includes `com.apple.security.smartcard` so `TKSmartCardSlotManager` can read YubiKey Management metadata once per attached key.

## Declarative defaults (Nix / dotfiles)

YKBar loads an optional read-only JSON file at `~/.config/ykbar/defaults.json` (or `$XDG_CONFIG_HOME/ykbar/defaults.json`) as the base layer underneath any changes made in Settings. Nicknames in `keyNicknames` match either the full decimal serial number or its last four digits:

```json
{
  "hudPosition": "underNotch",
  "screenEdgeGlow": true,
  "soundName": "Glass",
  "keyNicknames": {
    "5678": "work-nano",
    "9999": "keyring"
  }
}
```

Preview alerts or watch live detection events from the command line:

```sh
build/YKBarDev.app/Contents/MacOS/ykbar --test-fido
build/YKBarDev.app/Contents/MacOS/ykbar --test-pgp
build/YKBarDev.app/Contents/MacOS/ykbar --verbose
```

## Architecture

- `Sources/YKBarCore`: pure Swift parsing and state logic with zero AppKit or IOKit dependencies (`CTAPHIDParser`, `YubiKeyInfo`, `RequesterResolver`, `TouchStateMachine`, `SettingsStore`).
- `Sources/YKBar`: macOS AppKit and SwiftUI shell (`FIDOMonitor`, `SmartCardProbe`, `OpenPGPMonitor`, `ProcessInspector`, `TouchHUD`, `EdgeGlowOverlay`, `MenuBarMenu`, `SettingsWindow`, `SoundAlert`).
- `Tests/YKBarCoreTests`: Swift Testing unit tests covering CTAPHID frames, real YubiKey Management TLV payloads, SSH and git requester parsing, touch state transitions, and settings persistence.

## Limitations

- OpenPGP detection relies on macOS `CryptoTokenKit` unified log lines (`Time extension received` and `Card response received`), which an OS update could rename.
- Serial number and form factor discovery uses a single read-only CCID Management APDU on idle attach. If CCID is disabled on a key, YKBar falls back to passive USB HID properties (product name, product ID capabilities, and `bcdDevice` firmware version).
- Commands launched through detached multiplexers such as `tmux` or `launchd` lose the parent AI agent name in the process tree.
