# <img src="assets/yknotch.svg" width="32" height="32" align="absmiddle" alt=""> yknotch

Never miss a YubiKey touch prompt again. A native macOS notch HUD that expands the instant your key needs a touch.

https://github.com/user-attachments/assets/12b47f1b-7177-48e7-9607-eaf8391101d7

- **Notch-native:** Expands horizontally out of the MacBook notch with a pulsing Touch ID icon and 3 waving dots (falls back to a floating pill on non-notched / external displays).
- **Instant feedback:** Morphs into a green checkmark on touch, or a red `×` on timeout, with subtle custom sound effects.
- **Zero permissions:** Streams macOS's built-in `usbsmartcardreaderd` logs and plays audio via `AudioToolbox` — no Accessibility, Input Monitoring, Microphone, or Notification Center permissions required.
- **Tiny:** Small Objective-C codebase (`Cocoa` + `QuartzCore` + `AudioToolbox` + `PCSC`), zero external dependencies.

## Scope

Requires **macOS 11 (Big Sur) or later**. Works with any CCID smartcard touch — **GPG / OpenPGP** (including `gpg-agent` SSH) and **PIV**. Does not cover FIDO2 / WebAuthn browser passkeys or OpenSSH `*-sk` keys (which use USB HID rather than `usbsmartcardreaderd`).

## Install

### Homebrew

```sh
brew tap syhner/yknotch https://github.com/syhner/yknotch
brew install yknotch
brew services start yknotch
```

### Nix

Add `inputs.yknotch.url = "github:syhner/yknotch";` to your `flake.nix`, then:

```nix
imports = [
  inputs.yknotch.homeManagerModules.default
  # inputs.yknotch.darwinModules.default # for nix-darwin
];

services.yknotch = {
  enable = true;
  # silent = true;
};
```

You can also preview it without installing:

```sh
nix run github:syhner/yknotch -- preview
nix run github:syhner/yknotch -- preview timeout
```

### From source

Requires Xcode Command Line Tools (`xcode-select --install`):

```sh
make && sudo make install
```

<details>
<summary>Run at login via launchd</summary>

Save to `~/Library/LaunchAgents/com.yknotch.agent.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.yknotch.agent</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/local/bin/yknotch</string>
    <string>run</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ProcessType</key>
  <string>Interactive</string>
</dict>
</plist>
```

Then load it:

```sh
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/com.yknotch.agent.plist
```

</details>

## CLI

```text
Usage: yknotch <command> [options]

Commands:
  run                          Listen for YubiKey touch prompts
  preview    [confirm|timeout] Preview the notch HUD animation (default confirm, 3s)
  status                       Check if yknotch is running
  doctor                       Check daemon, smartcard, and log stream health
  completion <bash|zsh|fish>   Generate shell completion script
  version                      Print version and exit
  help       [command]         Print help and exit

Options:
  -h, --help                   Print this help and exit
  -V, --version                Print version and exit

Run 'yknotch <command> --help' for command options.
```

## How it works

While a YubiKey waits for a CCID touch, macOS's `usbsmartcardreaderd` logs `"Time extension received"` every ~300–1000ms. `yknotch` streams those events and immediately distinguishes:

- `received ...` with `dwLength > 2` → touched (confirm animation + sound)
- `received ...` with `dwLength: 2` (2-byte APDU error status) or receive timeout → timed out (`×` animation + sound)
