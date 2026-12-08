# Glass Guard

**Private remote access to your Mac from any web browser (Windows, Linux, another Mac, iPad or iPhone) that always hands the Mac back locked.**

Glass Guard is a small menu-bar app that sits next to [Glass](https://glassdesk.dev), the free, open-source remote desktop that
streams a Mac to a web browser. Glass gets you into your Mac. Glass Guard makes sure nobody else sees or uses it while you're
away: the Mac's own screen stays black during a session, anyone touching the Mac ends the session at once, and every session ends
on the macOS lock screen, raised *before* the screen comes back on.

It runs alongside an unmodified Glass, so Glass keeps updating as usual.

## Why use it

A typical remote desktop leaves your Mac exposed while you're connected, and often after you've left:

| Without Glass Guard | With Glass Guard |
|---|---|
| Anyone at the Mac can watch what you do remotely | The Mac's own displays are black for the whole session; your browser still sees everything |
| After you disconnect, the Mac sits unlocked until it locks by itself (if it ever does) | Every session ends on the lock screen, and the unlocked desktop is never shown |
| Someone at the Mac and you can fight over the mouse | Touching the Mac's keyboard, mouse or trackpad ends the remote session immediately |
| The browser viewer reconnects within a second and takes the Mac back | After someone at the Mac ends a session, Glass is stopped for 2 minutes, so nothing can reconnect |
| If the remote-access app crashes or freezes, the screen may be left black or unlocked | A separate watchdog process locks the Mac and restores the screen if Glass Guard crashes or freezes |

And because the viewing side is a web browser:

- **Any device, nothing to install but Tailscale.** Chrome, Edge or Firefox on Windows, Linux or another Mac; Safari on iPad,
  iPhone or Mac. A PC at work, a laptop, a tablet: all the same.
- **Nothing expires.** No viewer app to keep signed or renew: the browser is the viewer.
- **Private by setup:** with the recommended Glass settings below, the Mac is reachable only over your own
  [Tailscale](https://tailscale.com) network: no open ports, no relay, nothing visible on your Wi-Fi or the internet.

## How it works

```
any browser ──Tailscale──▶ Glass (screen + input) ──▶ your Mac
                                   │
                         Glass Guard watches who is viewing (4 times a second)
                                   │
 viewer connects ──▶ Mac's displays go black (gamma tables; Glass's video is unaffected)
 someone at the Mac ──▶ every Glass session ended, Glass stopped for 2 min
 last viewer leaves ──▶ lock screen raised and confirmed ──▶ display restored
```

- **Blackout:** the Mac's displays are blacked out through their gamma tables, which screen capture ignores, so your browser
  sees the normal desktop while the physical screen shows nothing. A helper process owns the gamma tables, and macOS restores
  them by itself if both processes die.
- **Lock before reveal:** when a session ends, the system's own Lock Screen command is called while the display is still black.
  Glass Guard waits for macOS to confirm the lock, then brings the display back.
- **Someone at the Mac:** the physical keyboard, mouse and trackpad are watched directly (IOKit HID), so Glass's remote input
  never triggers it. Small pointer drift is ignored; any key, click, touch or scroll counts.
- **2-minute pause:** when someone at the Mac ends a session, Glass's background service is stopped for 2 minutes, so the
  browser's automatic reconnect finds nothing. It starts again when the time is up, even across a Glass Guard restart.
- **Watchdog:** `glassguard-helper` receives a heartbeat every second. If Glass Guard crashes, or freezes for 4 seconds during a
  session, the helper locks the Mac, restores the display and reopens Glass Guard.

Glass Guard never unlocks the Mac, logs out or switches users. It sends nothing anywhere: it only talks to Glass on the same Mac.

## Requirements

- macOS 14 or newer (Apple Silicon or Intel)
- [Glass](https://glassdesk.dev) installed and set up on the Mac (`curl -fsSL glassdesk.dev | sh`), with Screen Recording and
  Accessibility allowed for it
- [Tailscale](https://tailscale.com) on the Mac and on every device you connect from, signed in to the same account
- On the device you connect from: only a recent browser (Chrome, Edge, Firefox, or Safari 26.4 or newer). No app to install
- Xcode command line tools, to build: `xcode-select --install`

## Install

```bash
git clone https://github.com/SanbedDas/glass-guard.git
cd glass-guard
./build.sh
```

This builds the app, installs it as `~/Applications/Glass Guard.app`, starts it and adds it to your login items. A lock-and-shield
icon appears in the menu bar.

Then allow one permission: **System Settings › Privacy & Security › Input Monitoring › Glass Guard**. It lets Glass Guard notice
someone using the Mac's keyboard, mouse or trackpad. It picks the permission up within a second, with no restart.

If you have an Apple Development certificate (from Xcode, free with an Apple ID), `build.sh` signs with it and macOS keeps the
permission across rebuilds. Without one the app is signed locally and works the same, but Input Monitoring has to be allowed
again after each rebuild.

Check that it works: `./build.sh --test` runs the unit tests. To watch what it would do without blacking out or locking anything,
start a dry run: `open -n ~/Applications/Glass\ Guard.app --env GG_DRYRUN=1 --env GG_HOME=/tmp/gg` (log in `/tmp/gg/activity.log`;
quit the normal copy first).

## Recommended Glass setup: Tailscale only

These make your Mac reachable only from your own Tailscale devices, with no connection to any outside server:

```bash
glass config bind tailscale,127.0.0.1   # listen only on Tailscale and this Mac
glass config privacy on                 # Glass also blanks the screen and blocks local input during sessions
glass config nearby off                 # don't announce this Mac on the local network
glass remote off                        # no "from anywhere" links through glassdesk.dev
glass config agents off                 # no AI agents from other devices
glass config account-open off           # no passkey access through a glassdesk.dev account
```

Two common snags:

- **Glass says Tailscale isn't signed in** although it is: the Mac App Store version of Tailscale doesn't put a `tailscale`
  command on the PATH. Add one where Glass's service looks (`/opt/homebrew/bin` or `/usr/local/bin`):
  ```bash
  printf '#!/bin/sh\nexec /Applications/Tailscale.app/Contents/MacOS/Tailscale "$@"\n' > /opt/homebrew/bin/tailscale
  chmod 755 /opt/homebrew/bin/tailscale
  ```
- **Port clashes:** Glass's web port defaults to 8080, and its HTTPS address uses 443. If another app already uses one (or
  `tailscale serve` owns 443), give Glass its own port by adding `--http-port 8820 --https-port 0` to `ProgramArguments` in
  `~/Library/LaunchAgents/dev.glassdesk.host.plist`, then restart it:
  `launchctl bootout gui/$(id -u)/dev.glassdesk.host; launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/dev.glassdesk.host.plist`.
  Running `glass setup` again may rewrite that file.

Turn on two-step login for your Tailscale account: with this setup, it is the way in.

## Using it

From any device signed in to your Tailscale, open `https://<your-mac>.<your-tailnet>.ts.net:<port>/` in the browser
(`glass status` on the Mac shows the address). A device that isn't on your Tailscale can't reach the Mac at all.

| Connecting from | Setup | Tips |
|---|---|---|
| **Windows PC** | Install Tailscale for Windows, sign in, open the address in Chrome or Edge | Ctrl+Shift+F for fullscreen. The Mac's ⌘ isn't your Ctrl by default; the viewer's menu has keyboard remapping options |
| **Linux PC** | Install Tailscale, sign in, open the address in Chrome, Chromium or Firefox | Ctrl+Shift+F for fullscreen |
| **Another Mac** | Tailscale, then Safari, Chrome or Firefox | ⌘ works as ⌘ |
| **iPad, iPhone** | Tailscale from the App Store, then Safari | For true fullscreen, tap Share › **Add to Home Screen** and start it from that icon; it runs without Safari's bars |

- If the Mac is locked, type your password at the lock screen from the viewer.
- When you leave, just close the page. The Mac locks before its screen comes back.
- **On a shared computer** (a lab or office PC), sign out of Tailscale when you're done, or remove that PC from your Tailscale
  devices. While it's signed in to your account, Glass treats it as yours, so anyone using it could open the address. They
  would land on the Mac's lock screen and still need your password, but it's better not to leave that open.

The menu-bar icon shows the state: a shield while watching, a crossed-out eye during a session, a lock while ending one. The menu
has **End Session and Lock**, **Allow Remote Access Now** (ends the 2-minute pause early), **Open Activity Log** and **Open at Login**.

## Limits

- After a restart with FileVault on, nothing runs until someone logs in at the Mac once.
- A MacBook sleeps when its lid closes, unless it's on power with an external display (or Glass's `lid-awake` setting is on).
- Displays that ignore gamma tables (AirPlay, Sidecar, DisplayLink) aren't blacked out by Glass Guard; Glass's own privacy screen
  still covers them.
- Glass Guard checks Glass every 0.25 s, so a new session can show on the Mac for up to about a quarter of a second before the
  screen goes black. The end of a session is always covered.
- The lock uses the private system call behind the Lock Screen menu command. A future macOS could change it; the activity log
  says whether each lock was confirmed.
- If Glass loses its Accessibility permission (for example after an update), the browser can't move the mouse, and Glass's
  privacy screen stops working. Glass Guard's blackout and lock keep working.

## Files

| Path | What |
|---|---|
| `App.swift` | The menu-bar app: watching Glass, blackout, ending sessions, the pause, the keyboard and trackpad watch |
| `Core.swift` | Decisions (session start and end, what counts as someone at the Mac); no system calls, unit-tested |
| `Helper.swift` | `glassguard-helper`, the watchdog that owns the gamma tables |
| `Tests.swift` | Unit tests (`./build.sh --test`) |
| `build.sh` | Build, sign, install |

Activity log: `~/Library/Application Support/Glass Guard/activity.log` (session starts and ends, how long each lock took,
local input; never screen contents or keystrokes).

## Uninstall

Quit Glass Guard from its menu, then:

```bash
rm -rf ~/Applications/Glass\ Guard.app ~/Library/Application\ Support/Glass\ Guard
defaults delete com.sanbeddas.glassguard
```

Remove it from System Settings › General › Login Items and from Input Monitoring if it is still listed.

## Credits

Glass is made by its own authors and is MIT-licensed: <https://github.com/Ntarasiuk/glass>. Glass Guard is an independent
companion and is not affiliated with Glass. The watchdog and lock-screen handling come from Porthole, a private Mac remote
desktop this project grew out of.

## License

MIT. See [LICENSE](LICENSE).
