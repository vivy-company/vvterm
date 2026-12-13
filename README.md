# VVTerm

[![macOS](https://img.shields.io/badge/macOS-13.3+-black?style=flat-square&logo=apple)](https://vvterm.com)
[![iOS](https://img.shields.io/badge/iOS-16.1+-black?style=flat-square&logo=apple)](https://vvterm.com)
[![Swift](https://img.shields.io/badge/Swift-6.0+-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![Source License](https://img.shields.io/badge/Source-GPL%203.0-blue?style=flat-square)](LICENSE)
[![Binary License](https://img.shields.io/badge/Binary-App%20Store%20EULA-6e7681?style=flat-square)](LICENSE-APPSTORE.md)
[![Sponsor](https://img.shields.io/badge/Sponsor-GitHub-ff69b4?style=flat-square&logo=github)](https://github.com/sponsors/vivy-company)

Your servers, always with you.

![VVTerm macOS](/web/src/preview.png)

VVTerm is an SSH terminal app for iOS and macOS. It uses Ghostty for terminal rendering, libssh2 and OpenSSL for SSH transport, OpenSSH for key files and signing, CloudKit for sync, and Keychain for local credential storage.

## Installation

[![Download on the App Store](https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg)](https://apps.apple.com/app/vvterm/id6757482822)

## Requirements

- Apple Silicon Mac
- Xcode 16.0 or later
- macOS 13.3 or later
- iOS 16.1 or later
- Zig 0.17.1 and the Xcode Metal toolchain to rebuild GhosttyKit
- CMake to rebuild the SSH libraries

Install the command-line build tools with Homebrew:

```sh
brew install zig cmake
zig version
```

## Build From Source

```sh
git clone https://github.com/vivy-company/vvterm.git
cd vvterm
./scripts/build.sh all
open VVTerm.xcodeproj
```

The build script supports `all`, `ghostty`, `ssh`, `verify`, `clean`, and `help`.

To rebuild only GhosttyKit, run `./scripts/build.sh ghostty`. This fetches the
pinned [Ghostty 1.4.0](https://github.com/ghostty-org/ghostty/tree/v1.4.0)
source and applies the patches in [scripts/patches/ghostty](scripts/patches/ghostty)
for Apple platforms, external I/O, padding, and selection. A patch failure
stops the build. The script replaces the macOS, iOS, and iOS Simulator libraries
and the bundled terminfo files. Run `./scripts/build.sh verify` and
`python3 scripts/verify_attributions.py` to check the result.

Run `./scripts/build.sh ssh` to rebuild the SSH libraries. The build uses
the key components of OpenSSH Portable and the [VVTerm patch](scripts/ssh/openssh-keys.patch).
It limits bcrypt to 1,024 rounds and disables external key providers.
The app uses libssh2 for SSH transport. On a Mac with OpenSSH 10.6 or later,
run `bash scripts/tests/ssh_keys.sh` to test keys and SFTP with a local server.

## Rex sessions

Select **Rex** as the transport and enter one address. VVTerm uses the host or socket name if you leave the server name empty. Rex manages persistence. Choose or create a terminal for a new tab. VVTerm reopens that terminal when the tab reconnects.

- `ssh://me@host` uses the SSH authentication settings. Add a port to the address if needed.
- `https://host` requires a trusted certificate and a private endpoint that permits access.
- `/path/to/server.sock` must be accessible from the app sandbox on this device.

Direct HTTPS and local socket connections show only the terminal. Use SSH for Files and Stats.

Choose **Browse Rex Sessions** in the terminal menu to open a session in another tab. The picker groups terminals by session on the current Rex server, including terminals created outside VVTerm.

For an SSH server, you can also select **Rex** under **Session Persistence**. The SSH host needs a running Rex server and the `rex` command. VVTerm opens the control and terminal streams through the Rex SSH helper. Rex sessions require API revision 31. They do not support custom startup commands, Mosh or Eternal Terminal.

Run `scripts/tests/rex_integration.sh` on macOS to test with an isolated local Rex server. Set `REX_BIN` if `rex` is outside your PATH. Set `REX_TEST_SSH=1` to also test through a temporary loopback OpenSSH server with forwarding disabled.

## Project Structure

```text
VVTerm/
├── App/                 # App entry and dependency composition
├── Core/                # Shared infrastructure
├── Features/            # Product features
└── Resources/           # Assets, themes, terminfo, and localizations

VVTerm-iOS/              # iOS configuration
VVTerm-macOS/            # macOS configuration
VVTermLiveActivity/      # ActivityKit target
VVTermShared/            # Types shared with the ActivityKit target
VVTermTests/             # Unit and integration tests
VVTermUITests/           # UI tests
Vendor/                  # Native dependencies
scripts/                 # Build and validation scripts
web/                     # Website for vvterm.com
```

Feature code uses four boundaries:

- `Domain` for pure types and rules
- `Application` for state and workflows
- `Infrastructure` for persistence, transport, and adapters
- `UI` for SwiftUI, AppKit, and UIKit presentation

## Main Dependencies

- [libghostty](https://github.com/ghostty-org/ghostty) for terminal emulation and rendering
- [swift-rex](https://github.com/wiedymi/swift-rex) for Rex connections and persistent terminals
- [libssh2](https://github.com/libssh2/libssh2) for SSH transport
- [OpenSSH Portable](https://www.openssh.org/portable.html) for SSH key files and signatures
- [OpenSSL](https://github.com/openssl/openssl) for cryptography

Xcode resolves the Swift package dependencies in the project.

## Documentation

- [CONTRIBUTING.md](CONTRIBUTING.md) for the contribution workflow
- [SECURITY.md](SECURITY.md) for vulnerability reports
- [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for third-party notices
- [CLA.md](CLA.md) for the contributor license agreement

## License

Source code in this repository is available under the [GNU General Public License v3.0](LICENSE). Official App Store binaries use the [VVTerm App Store EULA](LICENSE-APPSTORE.md).

Copyright © 2026 Vivy Technologies Co., Limited
