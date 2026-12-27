<div align="center">

<img src="docs/flip.png" width="230" alt="A light switch labelled Mullvad and Tailscale, flipping between the two">

# Flipside

**Left your Mac on the wrong VPN? Flip it back to Tailscale from your phone, then remote in.**

[![Build](https://github.com/liamliamliamd/flipside/actions/workflows/build.yml/badge.svg)](https://github.com/liamliamliamd/flipside/actions/workflows/build.yml)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-black)
![Swift](https://img.shields.io/badge/Swift-AppKit-f05138)
[![MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

</div>

## Why

I use [TailRemote](https://github.com/LewisOrton/tailremote) to control my Mac from anywhere. It connects through Tailscale, so it only works while Tailscale is on. If I leave home with the Mac on the Mullvad app instead, I'm locked out until I get back.

Flipside fixes that. It puts a light switch on a private web page that stays reachable **even while Tailscale is off on the Mac**. Open it on your phone, flip the switch, and tap **Open TailRemote** a few seconds later.

<div align="center">
<img src="docs/page.png" width="560" alt="The page on a phone. On the left the Mac is on Mullvad. On the right it is back on Tailscale, with a button to open TailRemote.">
</div>

It works the other way around too. With a Mullvad exit node, Tailscale gives the Mac a private IP address, but if Tailscale drops, the real one is exposed without warning. Flipside notices, moves to the Mullvad app, and goes back to Tailscale afterwards so you can connect again.

TailRemote is what I built it for, but it helps with anything that reaches your Mac over Tailscale, like SSH or screen sharing.

## Features

- **Remote rescue.** Turn Tailscale back on from your phone when the Mac is on Mullvad. One page lists every Mac that runs Flipside.
- **TailRemote button.** If the Mac runs TailRemote, the page links straight to it once Tailscale is back.
- **Automatic failover** in both directions, checked against real traffic and not only the VPN's own status.
- **Lockdown.** If neither VPN works, all traffic is blocked until Mullvad works again. Turn it off in Settings if you would rather stay online.
- **Returns to Tailscale** about two minutes after a drop, or when nobody has used the Mac for 10 minutes. If Tailscale keeps failing, it waits longer between tries.
- **Location picker** for every Mullvad city available in Tailscale.
- **Pause** both VPNs for 5 minutes, 15 minutes, or until you flip the switch.
- **Lives where you want it:** a switch on the desktop, a live icon in the menu bar, or both.
- **Small and native:** Swift and AppKit, with no accounts or analytics. The optional web page is written in Go.

## Install

You need macOS 13 or later, [Mullvad VPN](https://mullvad.net/download/vpn/macos), and [Tailscale](https://tailscale.com/download/mac) with the [Mullvad add-on](https://tailscale.com/kb/1258/mullvad-exit-nodes), both signed in.

**The easy way**, in Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/liamliamliamd/flipside/main/install.sh | bash
```

It checks that both VPNs are ready, lets you pick a city, and installs the latest release. You can [read the script](install.sh) first.

**Or download it**

1. Get `Flipside.zip` from the [latest release](https://github.com/liamliamliamd/flipside/releases/latest) and move Flipside to `/Applications`.
2. Open it. Flipside isn't notarized by Apple, so macOS blocks it the first time. To allow it, go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. Pick a Tailscale location and click **Start Flipside**. Nothing changes until you do.

<details>
<summary><b>For developers: build it from source</b></summary>

You need Xcode's command line tools, and [Go](https://go.dev/dl/) for the web page. The first build takes a few minutes.

```sh
git clone https://github.com/liamliamliamd/flipside.git
cd flipside
./build.sh
```

This installs Flipside in `/Applications` and opens it.

</details>

**Set up your phone**

1. On the Mac, open Flipside's **Settings → Web page** and turn on **Switch from other devices**.
2. Click **Sign In…** and approve the new device with your usual Tailscale account.
3. On your phone, with Tailscale on, open **http://flipside**.

Turn on **Open at login** in Settings as well, so the page comes back after a restart.

**Uninstall**

```sh
curl -fsSL https://raw.githubusercontent.com/liamliamliamd/flipside/main/install.sh | bash -s uninstall
```

This removes the app, its settings and its log. Mullvad and Tailscale stay as they are.

## Usage

| Action | How |
| :--- | :--- |
| Switch VPN | Click the lever, or pick a side in the menu bar |
| Change city | Menu bar → **Tailscale Location** |
| Switch from another device | **Settings** → **Web page**, then sign in and open the address it shows |
| Block or allow traffic when both VPNs fail | **Settings** → **Lockdown** |
| Pause both VPNs | Menu bar → **Both Off** |
| Move the switch | Drag the plate |
| Size, sound, top bar, Dock, login | Menu bar → **Settings** |
| Flip from a script or SSH | `pkill -USR1 -x Flipside` |

## How it works

<div align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/flow-dark.png">
  <img src="docs/flow-light.png" width="760" alt="If Tailscale drops, Flipside switches to Mullvad. It returns to Tailscale on a timer, or when you are away.">
</picture>
</div>

Flipside controls the official `tailscale` and `mullvad` command line tools. It does not install a network extension or need administrator access.

**The web page.** When the Mac is on Mullvad, its usual Tailscale address is gone, so the page can't use it. A small helper joins the tailnet as a second device, using Tailscale's [userspace networking](https://tailscale.com/kb/1112/userspace-networking). It never touches the system's routes, so it runs alongside either VPN. The page only answers devices signed in as the same Tailscale user, and it can choose a VPN but not turn both off. The first Mac gets the address `http://flipside`, and any others are at `http://flipside-<name of the Mac>`. Helpers find each other, so every page lists all the Macs and can switch any of them.

**Detecting a drop.** Every second it checks the active VPN's status and, for Tailscale, whether the system route still goes through it. Mullvad's status changes are also streamed as they happen. About every 15 seconds it confirms with Mullvad that traffic really leaves through one of its servers. If traffic is exposed on two checks in a row, or nothing gets through on three, that counts as a drop.

**Switching.** One VPN is shut down before the other starts, because running both makes each one unstable. The switch only counts as finished once traffic is confirmed to be private. Otherwise Flipside goes to the other side.

**When neither works.** In lockdown, Flipside leaves Mullvad trying to connect, which blocks all other traffic. It retries Mullvad every 30 seconds, but not Tailscale, because that would mean unblocking first. Choose **Unblock Internet** in the menu bar to get back online, for example to sign in to hotel Wi-Fi. With lockdown off, both VPNs are turned off instead, and Flipside tries again every 2 minutes.

**If Flipside stops.** A separate watchdog process restores the internet if Flipside crashes or hangs while traffic is blocked. Quitting Flipside or restarting the Mac also ends the block.

## Known limits

- Lockdown covers both VPNs failing, not the moment between them. Your real IP address can be visible for a few seconds during a switch. If that is a serious risk for you, use Mullvad's own lockdown mode without Flipside, which turns it off when it switches.
- While lockdown is blocking, the Mac can't be reached remotely, including through the web page.
- While Mullvad is active, only the web page can be reached over Tailscale, not the rest of the Mac.
- It protects the Mac only while it is running, and the web page needs the Mac to be awake.
- It runs on macOS only.

## Privacy

To check the connection, Flipside contacts `am.i.mullvad.net` and, if that doesn't answer, `captive.apple.com`, the page macOS uses for the same purpose. The web page, if you turn it on, connects through Tailscale like any other device, with Tailscale's diagnostic logs turned off. Flipside keeps its log on the Mac, in `~/Library/Logs/Flipside.log`.

## Project layout

| Path | Contents |
| :--- | :--- |
| `Sources/` | The Mac app, in Swift. `Switcher.swift` holds the switching and recovery logic. |
| `remote/` | The web page and the helper that serves it, in Go |
| `Resources/` | Images, and the watchdog that restores the internet if Mullvad gets stuck |
| `install.sh` | The Terminal installer |
| `build.sh` | Builds the app and installs it |

## License

[MIT](LICENSE). Flipside is an independent project and is not affiliated with Mullvad, Tailscale or TailRemote.
