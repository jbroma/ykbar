# YKBar

Native macOS menu bar companion and touch-alert HUD for YubiKeys. `Sources/YKBarCore` holds pure, testable logic and `Sources/YKBar` holds the AppKit and SwiftUI app.

## Build and test

- `swift test` runs `YKBarCoreTests`.
- `make app` builds and signs `build/YKBarDev.app` (`dev.ykbar.dev`).
- `make production` builds `build/YKBar.app` (`dev.ykbar`).
- `make icon` regenerates `Support/AppIcon.icns` and `docs/images/icon.png` from `Support/icon/render.swift`.

## Design constraints

- Never write to the YubiKey FIDO HID interface (`IOHIDManager` stays strictly passive read-only).
- Never run a CCID `TKSmartCard` probe while a touch request is active. Probe each newly attached slot once when idle, with a short timeout.
- Keep `YKBarCore` free of AppKit, SwiftUI, IOKit, and CryptoTokenKit imports so every parser and state transition stays unit-tested under `swift test`.
- Update `README.md` when user-visible behavior or build targets change.
