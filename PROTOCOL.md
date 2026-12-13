# WeMo Crock-Pot local protocol
Recovered from the code of the Wemo iOS app 2.0.4. Not yet confirmed against the real cooker.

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
