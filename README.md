# Flipside

Flipside is a macOS light switch that moves your Mac between two VPN connections: the Mullvad app, and Tailscale with a Mullvad exit node.

<img src="docs/flip.png" width="180" alt="A wall light switch with Mullvad above the lever and Tailscale below it. The lever flips between them.">

It also works from your phone, even when the Mac's own Tailscale is off:

1. The Mac is on Mullvad, so `ssh you@your-mac` over Tailscale can't reach it.
2. On your phone, with Tailscale on, open `http://flipside` and tap the switch.
3. The page changes from **Mullvad** to **Tailscale**, usually within several seconds.
4. `ssh you@your-mac` connects, if Remote Login is on.

<img src="docs/page.png" width="480" alt="The page on a phone. Before the tap, the Mac called studio is on Mullvad. After it, the Mac is on Tailscale and there is an Open TailRemote button.">

The page stays reachable because a separate helper on the Mac joins your tailnet as its own device, `flipside`.

If the Mac runs [TailRemote](https://github.com/LewisOrton/tailremote), the page also shows an **Open TailRemote** button once Tailscale is on.

## Requirements

- macOS 13 or later, on Apple silicon or Intel
- [Mullvad VPN](https://mullvad.net/download/vpn/macos), with time left on the account
- [Tailscale](https://tailscale.com/download/mac) on the Mac and the phone, signed in as the same user
- Tailscale's [Mullvad add-on](https://tailscale.com/kb/1258/mullvad-exit-nodes), turned on for the Mac

The add-on is paid and billed by Tailscale. A regular Mullvad account doesn't include it, and setup can't finish without it.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/liamliamliamd/flipside/main/install.sh | bash
```

This downloads the latest release to Applications and opens it. You can [read the script](install.sh) first, or [build from source](#build-from-source).

The setup window checks each requirement and continues when it's ready.

- Tailscale can't sign in while Mullvad is connected, so setup asks you to pause Mullvad. **Your real IP address is visible until Tailscale and the add-on are working.**
- If you've turned on the add-on and setup doesn't see it, click **I Turned It On**.
- At **Your phone**, click **Sign In…** to add the helper to your tailnet. This is a second sign-in, separate from the Mac's.

<details>
<summary>Installing from the zip file</summary>

Download `Flipside.zip` from the [latest release](https://github.com/liamliamliamd/flipside/releases/latest) and move the app to Applications. Flipside isn't notarized by Apple, so macOS blocks it the first time. Go to **System Settings → Privacy & Security** and click **Open Anyway**.

</details>

## First use

Try the whole trip while you're still at the Mac:

1. Turn off Wi-Fi on your phone and turn on Tailscale. Scan the code from setup, or open `http://flipside`.
2. Switch to Mullvad, wait for the page to say **Mullvad**, and reload it. It should still open.
3. Switch back to Tailscale and connect with SSH, using the Mac's usual Tailscale name. `flipside` is only the switch.

Before you leave, check that **Open at login** is on in **Settings** and that the Mac won't go to sleep.

You can't reach the switch if the Mac is asleep, offline or logged out, or if Flipside isn't running.

## Controls

| Control | Action |
| :--- | :--- |
| Click the lever | Switch VPN |
| Drag the plate | Move the switch |
| Menu bar → **Tailscale Location** | Choose the Mullvad city Tailscale uses |
| Menu bar → **Both Off** | Turn both VPNs off for 5 minutes, 15 minutes or until you flip it |
| Menu bar → **Connect Phone…** | Show the code for your phone |
| Menu bar → **Hide Switch** | Keep Flipside running without the switch on the desktop |
| Menu bar → **Settings…** | Lockdown, web page, automatic return, size, sound, login |
| `pkill -USR1 -x Flipside` | Switch VPN from a script |
| `pkill -USR2 -x Flipside` | Turn both VPNs off from a script |

With Flipside on more than one Mac, each page lists all of them. The first is `http://flipside`, and the others are `http://flipside-<name>`.

## What happens when

**You switch.** One VPN turns off before the other turns on. Your real IP address can be visible in between, usually briefly, but longer if a VPN is slow to connect.

**The other VPN doesn't connect.** Flipside goes back to the one you were on.

**The VPN you're using drops.** Flipside switches to the other one. After a Tailscale drop, it tries Tailscale again two minutes later, then less often if it keeps failing.

**Neither VPN connects.** Lockdown is on by default. Flipside blocks the internet until Mullvad connects again, and **you can't reach the Mac or the page during that time**. **Unblock Internet** in the menu bar ends it. With lockdown off, both VPNs turn off, your real IP address is visible, and Flipside tries again every two minutes.

**You use Mullvad's own lockdown mode.** Flipside turns it off when it switches to Tailscale or turns both VPNs off, and doesn't turn it back on. If your real IP address must never be visible, don't use Flipside.

**Flipside quits or crashes.** The current VPN stays on, but nothing switches if it drops. If traffic is still blocked about 45 seconds after a crash, a [watchdog](Resources/watchdog.sh) disconnects Mullvad to restore the internet.

<details>
<summary>How drops are detected</summary>

About once a second, Flipside checks the VPN's status and, on Tailscale, whether the Mac's internet route goes through it. About every 15 seconds, it asks `am.i.mullvad.net` whether the request came from a Mullvad server.

A drop can go unnoticed for several seconds or more. The route check covers IPv4 only, and none of this tests DNS or each app's traffic. If Mullvad's site doesn't answer but the internet works, Flipside relies on the route.

</details>

## Troubleshooting

**`http://flipside` doesn't open.** Check that the phone has Tailscale on, with the same user. Try the full address in **Settings → Web page**. If your tailnet has custom access rules, allow the phone to reach the `flipside` device on port 80.

**The page stopped working after months.** The helper's sign-in expires like any other Tailscale device, after 180 days by default. Sign in again in **Settings → Web page**, or [turn off key expiry](https://tailscale.com/kb/1028/key-expiry) for `flipside`.

**Open TailRemote doesn't appear.** TailRemote has to be running on its usual port, 7443, with the Mac on Tailscale. The button can take about 30 seconds.

**The Mac has no internet.** Choose **Unblock Internet**, or **Both Off** if you don't see it. If Flipside isn't running, disconnect in the Mullvad app.

The log is at `~/Library/Logs/Flipside.log`.

## Privacy

- Flipside has no accounts or analytics, and the log stays on the Mac.
- It contacts `am.i.mullvad.net` and `captive.apple.com` to check the connection.
- The page only answers devices signed in as the same Tailscale user. Shared and tagged devices are refused.
- The page uses HTTP inside your tailnet, where Tailscale encrypts the traffic. The helper's diagnostic logs are turned off.
- With the add-on, [Tailscale manages a Mullvad account for you](https://tailscale.com/kb/1258/mullvad-exit-nodes) and knows it's yours.

## Build from source

You need Xcode's command line tools, and [Go](https://go.dev/dl/) for the phone page. Without Go, the app builds without it.

```sh
git clone https://github.com/liamliamliamd/flipside.git
cd flipside
./build.sh
```

This replaces Flipside in Applications and opens it. The Mac app is in [`Sources`](Sources), and the helper and page are in [`remote`](remote).

## Uninstall

```sh
curl -fsSL https://raw.githubusercontent.com/liamliamliamd/flipside/main/install.sh | bash -s uninstall
```

This removes the app, its settings and its log, but not Mullvad or Tailscale. Remove the `flipside` device in the [Tailscale admin console](https://login.tailscale.com/admin/machines).

## License

[MIT](LICENSE). Not affiliated with Mullvad, Tailscale or TailRemote.
