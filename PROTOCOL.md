# WeMo Crock-Pot local protocol
Recovered from the code of the Wemo iOS app 2.0.4. See the end for what has been confirmed on a real cooker.

- Device description: `GET http://<ip>:<port>/setup.xml` (friendlyName, UDN, deviceType). Port is usually 49153; try 49152-49155. The port can change after a reboot.
- Control: `POST http://<ip>:<port>/upnp/control/basicevent1`, headers `Content-Type: text/xml; charset="utf-8"` and `SOAPACTION: "urn:Belkin:service:basicevent:1#<Action>"`. Body is a SOAP 1.1 envelope containing `<u:Action xmlns:u="urn:Belkin:service:basicevent:1">args</u:Action>`.
- `GetCrockpotState` (no args) returns `mode`, `time`, `cookedTime`.
- `SetCrockpotState` takes `mode`, `time`.
- `mode`: 0 Off, 1 Idle (read only, never send it), 50 Warm, 51 Low, 52 High.
- `time`: minutes left. Valid timer: 1...1425. 1500 is a sentinel: when read, it means "ignore this value"; when sent, it accompanies a mode change that sets no timer.
- What the old app sends: mode change to Warm/Low/High -> time 1500. Setting a timer -> the chosen mode and minutes. Off -> time 0 if the last read time was 1...1425, otherwise 1500.
- `cookedTime`: the old app stores this as its start time. Exact meaning unknown; parse it, do not display it.

## Cross-check with other projects
Compared with `danielsza/wemo_crockpot` (Home Assistant) and the `pywemo` library it uses. Facts only: the former has no license, so none of its code may be copied here.

- Both agree on the action names, the `mode`/`time` arguments, minutes as the unit, and modes 0, 50, 51, 52.
- 65535 in `time` or `cookedTime` means "not set". Treat as no timer.
- `cookedTime` is described as minutes already cooked. The old app only calls it a start time, so check on the cooker.
- pywemo re-reads the state after each set because the cooker may not be ready: do the same.
- CONFLICT: on a mode change with no new timer, wemo_crockpot sends time 0 and the Wemo app sends 1500. This app follows the Wemo app. Check on the cooker whether each one keeps or clears a running timer.
- The README says the cooker turns itself off when its timer ends. Unverified: check before the app says so.

## Wi-Fi setup

Recovered from the old app and cross-checked with pywemo (MIT). Since confirmed on a real cooker; see the end.

- In setup mode the cooker runs an open network named `WeMo.SlowCooker.xxx` and answers at `10.22.22.1` (ports as above).
- `WiFiSetup:1` at `/upnp/control/WiFiSetup1`: `GetApList` -> `ApList`; `ConnectHomeNetwork(ssid, auth, password, encrypt, channel)` -> `PairingStatus`; `GetNetworkStatus` -> `NetworkStatus` (0 trying, 1 joined, 2 password too short, 3 nearly joined); `CloseSetup`.
- `metainfo:1` at `/upnp/control/metainfo1`: `GetMetaInfo` -> `MetaInfo` = `mac|serial|sku|firmware|...`.
- `ApList` lines after a header line: `ssid|channel|signal|AUTH/ENCRYPTION,`.
- Password: device key = first 6 of MAC + serial + last 6 of MAC. Salt = its first 8 characters, IV = its first 16, AES key = MD5(device key + salt). AES-128-CBC, PKCS7, Base64.
- CONFLICT: pywemo appends two hex bytes (Base64 length, password length). The old app does that only for firmware numbers below 2319. We try with, then without.
- This protects the password only weakly: the setup network is open and the key inputs are readable on it.

## Confirmed on the real cooker (2026-12-13)

- Wi-Fi setup through the app worked. Firmware `WeMo_WW_2.00.11423.PVT-OWRT-Jarden`. Which password format it accepted wasn't recorded.
- `setup.xml` on port 49153, device type `urn:Belkin:device:crockpot:1`.
- `GetCrockpotState` while off: `mode` 0, `time` 0, `cookedTime` 0, plus a `timeStamp` field. `binaryState` in `setup.xml` was 1 at the time, so don't use it as on/off.
- The owner has since used the app's normal controls on the real cooker. Not recorded: what a mode change does to a running timer, and what the cooker does when its timer ends.
