# Ghostpane

Use the monitor of a Windows PC as a wireless extra display for your Mac.

## Requirements

- A Mac with Apple Silicon and macOS 14 or later (tested on macOS 27.3 only)
- A PC with 64-bit Windows 10 or 11
- Both on the same network, ideally with the PC on Ethernet

## Install

**PC:** run `Ghostpane-Setup.exe`. Windows may warn that the publisher is
unknown: choose *More info*, then *Run anyway*. If Smart App Control is on,
Windows blocks Ghostpane, because it is not signed yet. The window shows whether
the PC is ready for a Mac. Once closed, Ghostpane keeps waiting in the
notification area, and it starts with Windows.

**Mac:** open the `.dmg` and drag Ghostpane to Applications. The first time,
macOS refuses to open it: go to System Settings > Privacy & Security and click
*Open Anyway*. The window lists the PCs on your network:

1. Click *Allow* to turn on screen recording, and reopen Ghostpane.
2. Click *Connect* next to your PC, and type the code it shows.

From then on, Ghostpane connects by itself whenever it is open. Closing its
window on the Mac quits it and removes the display: minimize it instead. Press `q` or
`Esc` on the PC to close the display.

If the PC is not listed, use *Connect by Address*. The address is in the
Ghostpane window on the PC.

## Security

The connection is encrypted, and both computers check each other's identity
after pairing. See [docs/protocol.md](docs/protocol.md).

## Build

- Mac app: `make dmg`, with Xcode's command line tools
- Windows installer: `windows\package.ps1`, on Windows
- Tests: `make test`, with the .NET 10 SDK; `make test-app` also shows a virtual
  display for a few seconds, so quit Ghostpane first

Ghostpane relies on `CGVirtualDisplay`, a private macOS API that any update may
break. The Windows installer includes [mpv](https://mpv.io), under the GPL.
