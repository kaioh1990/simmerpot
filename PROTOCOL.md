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
