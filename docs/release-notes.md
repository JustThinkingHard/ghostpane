Use the monitor of a Windows PC as a wireless extra display for your Mac.

**You need** a Mac with Apple Silicon and macOS 14 or later, and a PC with 64-bit Windows 10 or 11, on the same network. This is an early version: on the Mac side, it has only been tested on an M6 with macOS 27.3.

### On the PC
Run **Ghostpane-Setup.exe**. If Windows warns about an unknown publisher, choose *More info*, then *Run anyway*.

If **Smart App Control** blocks it, there is no such button. Please do not turn this protection off for Ghostpane: a Microsoft Store version is planned.

### On the Mac
1. Open the **.dmg** and drag Ghostpane to Applications.
2. Open it. macOS refuses the first time: go to System Settings > Privacy & Security and click *Open Anyway*.
3. In Ghostpane, click *Allow* to turn on screen recording, then reopen it.
4. Click *Connect* next to your PC and type the code it shows.

Press `q` or `Esc` on the PC to close the display.

Ghostpane relies on a private macOS feature that a system update may break. The Windows installer includes [mpv](https://mpv.io), under the GPL.
