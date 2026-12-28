# <img src="assets/yknotch.svg" width="32" height="32" align="absmiddle" alt=""> yknotch

Never miss a YubiKey touch prompt again. A native macOS notch HUD that expands when your key needs a touch.

![yknotch notch HUD demo](assets/demo.webp)

<details>
<summary>Watch with sound</summary>

https://github.com/user-attachments/assets/12b47f1b-7177-48e7-9607-eaf8391101d7

</details>

- **Notch-native:** Expands horizontally out of the MacBook notch with a pulsing Touch ID icon and 3 waving dots (falls back to a floating pill on non-notched / external displays).
- **Touch feedback:** Shows a green checkmark on success or a red `×` on timeout or denial, with subtle custom sound effects.
- **Zero permissions:** Uses macOS IOKit and the unified log — no Accessibility, Input Monitoring, Microphone, or Notification Center permissions required.
- **Tiny:** Small Objective-C codebase (`Cocoa` + `QuartzCore` + `AudioToolbox` + `PCSC` + `IOKit`), zero external dependencies.

## Scope

Requires **macOS 11 (Big Sur) or later**.

- **Smartcard (CCID)** — OpenPGP, including SSH via `gpg-agent`, and PIV.
- **USB YubiKey (FIDO2)** — OpenSSH `*-sk` keys (`libfido2`) by default, and browser WebAuthn security keys with `--webauthn`. Passkeys stored on the Mac are outside this scope.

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
  # webauthn = true;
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
  doctor                       Check daemon, smartcard, FIDO2, and log stream health
  completion <bash|zsh|fish>   Generate shell completion script
  version                      Print version and exit
  help       [command]         Print help and exit

Options:
  -h, --help                   Print this help and exit
  -V, --version                Print version and exit

Run 'yknotch <command> --help' for command options.
```

## How it works

**Smartcards.** A `Time extension received` message from `usbsmartcardreaderd` shows the prompt. yknotch infers a touch from a data response and a timeout from a two-byte status response or a receive timeout. If messages stop for 2.2 seconds, the HUD closes quietly.

**FIDO2 (WebAuthn).** Off by default because Chromium browsers blink plugged-in USB security keys even during macOS Touch ID passkey prompts. Pass `--webauthn` (or set `services.yknotch.webauthn = true`) to listen for user-presence requests on the YubiKey’s USB FIDO interface using IOKit. A response on the same key and channel triggers a checkmark on success, a red `×` on denial or timeout, or a quiet dismissal on cancellation, and dummy touches after `CTAP2_ERR_NO_CREDENTIALS` are ignored. The checkmark reflects the key’s response; the website still has to verify it. yknotch sends no commands to the key and never stores or logs report contents.

**Exclusive access.** Some clients, including libfido2, block other apps from receiving reports. For these clients, yknotch shows a prompt after one second of exclusive access and dismisses quietly when the device is released. Long device scans can trigger a false prompt.

## Tests

Run `nix flake check` or `make test` to replay synthetic FIDO reports and log events without a YubiKey or GUI. Use `./yknotch preview` and `./yknotch preview timeout` to check the animations manually.
