# Simmerpot

A free iPhone, iPad and Apple Watch app that controls a Crock-Pot slow cooker
with WeMo over your home Wi-Fi, now that Belkin's Wemo app is gone. No account,
no cloud, nothing collected.

<p>
<img src="docs/screenshots/cooking.png" width="260" alt="Cooking on Low with 4 h 30 min left">
<img src="docs/screenshots/manual.png" width="260" alt="The built-in manual">
</p>
<img src="docs/screenshots/duo-open.png" width="540" alt="The wide layout on an open iPhone Duo">

Screenshots use the built-in demo mode.

## Install

You need iOS 18 or later (watchOS 11 for the Watch app) and a Crock-Pot slow
cooker with WeMo.

**Sideload the IPA:** download it from the
[latest release](https://github.com/kaioh1990/simmerpot/releases/latest) and
install it with the sideloading tool you use. The IPA isn't signed; the tool
signs it with your Apple account. It contains the iPhone/iPad app and widget.
The widget needs an App Group, so it may stay empty if your tool doesn't set
one up.

**Build it yourself** (needed for the Apple Watch app), with Xcode 27:

1. Open `SlowCooker.xcodeproj`.
2. For each target, choose your own team under Signing & Capabilities.
3. Replace `com.kaioh.simmerpot` with an ID of your own everywhere it appears:
   the bundle IDs, the Watch app's companion ID, the App Group in both
   `.entitlements` files, and `Shared/StatusStore.swift`.
4. Run the `SlowCooker` scheme on your iPhone.

Apps signed with a free Apple account stop opening after 7 days and need
signing again.

## Using it safely

This controls a heating appliance, and it comes with no warranty. The app can't
know what the cooker does when its timer ends, so check the cooker itself. The
cooker has no password: never forward its port to the internet. To reach it away
from home, use a VPN into your home network, such as Tailscale with a subnet
router.

## Not affiliated

Simmerpot is not affiliated with or endorsed by Crock-Pot, Newell Brands or
Belkin. Their names are used only to say which cookers it works with.

## What it does

The device protocol is documented in [PROTOCOL.md](PROTOCOL.md). The Xcode
project, target and source folder are still called `SlowCooker`.

- Read the cooker's state (Off / Idle / Warm / Low / High) and time left.
- Set Warm / Low / High, or turn it Off.
- Cook timer in 30-minute steps from 30 minutes to 23 h 30 min. The default
  choice is "No timer", or "Keep current timer" while a timer is running.
- Finds the cooker by scanning the local /24, remembers it (UDN, name, host,
  port), and lets you type an IP address (optionally `:port`) by hand.
- **Use without Wi-Fi** (direct connection, off by default; see below): put the cooker on its own open
  `WeMo.SlowCooker.xxx` network and control it with no router, for example
  camping or in a car. A direct cooker is never saved over the home cooker.
- A **Settings** screen (gear button) with the cooker's name and address,
  "Forget this cooker", Wi-Fi setup, demo mode, the Manual,
  and About.
- An in-app **Manual** with a searchable chapter list, and contextual
  "Learn more" links from the not-found screen and the timer card.
- Built-in **demo mode** that simulates a cooker in memory and never touches the
  network, plus a Python fake cooker for testing against the real HTTP path.
- A **Home Screen widget** and a **Lock Screen countdown** (Live Activity) that
  show the last confirmed reading and its expected end time, and a local
  **"Timer should have ended"** reminder — all honest about the fact that the
  app never knows what the cooker does when its timer ends.
- **Siri and Shortcuts**: "Check Slow Cooker" (read only) and "Turn Off Slow
  Cooker" (only reports Off once a reading confirms it). No Siri action starts
  heat.
- An **Apple Watch app** that shows the last confirmed reading and sets Warm,
  Low or High (each with an explicit timer step) or turns the cooker off — via
  the iPhone, or directly on home Wi-Fi.

## Build from the command line

Requires Xcode 27. No third-party packages.

```sh
xcodebuild -project SlowCooker.xcodeproj -scheme SlowCooker \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
```

## Direct connection (no Wi-Fi)

**Off by default, and never tested on a real cooker.** Getting a cooker into
setup mode means resetting it, which clears its home Wi-Fi. To build with it,
add `SIMMERPOT_DIRECT_MODE` to the app target's Active Compilation Conditions.

In setup mode the cooker runs its own open network (`WeMo.SlowCooker.xxx`) and
answers at `10.22.22.1`. A phone on that network can control it with no router.

- On launch, if the saved home cooker doesn't answer, the app tries the setup
  address once (short timeout) before the /24 scan.
- The not-found screen has a "Use without Wi-Fi" button with the steps and
  warnings, and a Connect button.
- While connected this way the main screen shows a "Direct connection" label.
- A direct endpoint is never persisted, so it can't overwrite the saved home
  cooker. If a direct cooker disappears, the usual "Last known" behaviour
  applies (it may still be on).

## Manual

Chapters live in `SlowCooker/Manual/*.md`, one file per chapter with a numbered
filename prefix. They are bundled and shown natively (no web view): a
searchable chapter list with headings, paragraphs, numbered and bulleted
lists, and `> Tip:` / `> Warning:` callouts. A small strict parser
(`SlowCooker/Manual/ManualParser.swift`) rejects any line it doesn't know, so a
typo in a chapter fails the tests.

## Privacy

`PrivacyInfo.xcprivacy` declares no tracking and no collected data. The app
talks only to the cooker on your local network.

## Test

```sh
xcodebuild -project SlowCooker.xcodeproj -scheme SlowCooker \
  -destination 'platform=iOS Simulator,name=iPhone Duo' test CODE_SIGNING_ALLOWED=NO
```

## Fake cooker

`tools/fake_cooker.py` is a Python standard-library fake that binds to
`127.0.0.1` and serves `setup.xml` and both SOAP actions with the semantics in
PROTOCOL.md.

```sh
python3 tools/fake_cooker.py
python3 tools/fake_cooker.py --port 49152 --fail-reads --ignore-sets --slow 0.5
python3 tools/fake_cooker.py --fault-sets
python3 tools/fake_cooker.py --drop-set-replies
python3 tools/fake_cooker.py --setup-mode
python3 tools/fake_cooker.py --setup-mode --setup-format lengths
```

Flags:

- `--port N` — port to listen on (default 49153).
- `--fail-reads` — return a SOAP fault for `GetCrockpotState`.
- `--ignore-sets` — return a normal success for `SetCrockpotState` but don't
  apply the change (the realistic "cooker ignored it" failure).
- `--fault-sets` — return a SOAP fault for `SetCrockpotState` and don't apply it.
- `--drop-set-replies` — apply `SetCrockpotState`, then close the connection
  with no reply (simulates a lost reply).
- `--slow N` — sleep `N` seconds before each response.
- `--setup-mode` — also serve the Wi-Fi setup actions at
  `/upnp/control/WiFiSetup1` and `/upnp/control/metainfo1` (`GetApList`,
  `GetMetaInfo`, `ConnectHomeNetwork`, `GetNetworkStatus`, `CloseSetup`), so the
  "Set up cooker Wi-Fi" sheet can be exercised against the real HTTP path.
- `--setup-format lengths|plain|either` — whether `ConnectHomeNetwork` requires,
  forbids, or accepts the two hex length bytes on the encrypted password
  (default `either`). The only password the fake accepts is `test-password-1`;
  it decrypts the password with `openssl` and only logs "password correct" or
  "password wrong", never the password.

To use setup mode from the simulator, run the fake with `--setup-mode`, then
launch the app with the environment variable `SLOWCOOKER_SETUP_HOST=127.0.0.1`
and tap "Set up cooker Wi-Fi".

Every request is logged to stdout. The simulator shares the Mac's loopback, so
in the app, on the "No slow cooker found" screen, type `127.0.0.1` into the
"Enter the cooker's address" field (or `127.0.0.1:49152` if you used a
different port). If no port is typed, all four control ports are tried.

## Safety behaviour

Because this is a heating appliance, the app never shows a requested state as if
it were real: after every set it shows "Sending…", reads the state back (up to
three times, one second apart), and only shows the new mode once a read confirms
it. Set commands are never sent automatically — only from an explicit button.
Off needs no confirmation, is always available once a cooker is known, and
supersedes any pending command. When reads fail, the old state is greyed out as
"Last known" with its time and a note that the cooker may still be on.

## License

[MIT](LICENSE)
