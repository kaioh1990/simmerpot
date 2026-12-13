#!/usr/bin/env python3
"""Fake Belkin WeMo Crock-Pot for testing the Slow Cooker app.

Binds to 127.0.0.1 (port 49153 by default) and serves setup.xml plus the two
SOAP actions described in PROTOCOL.md. Python standard library only.

    python3 tools/fake_cooker.py
    python3 tools/fake_cooker.py --port 49152 --fail-reads --ignore-sets --slow 0.5
    python3 tools/fake_cooker.py --fault-sets
    python3 tools/fake_cooker.py --drop-set-replies
    python3 tools/fake_cooker.py --setup-mode
    python3 tools/fake_cooker.py --setup-mode --setup-format lengths

With --setup-mode the cooker also answers the Wi-Fi setup actions at
/upnp/control/WiFiSetup1 and /upnp/control/metainfo1, exactly as PROTOCOL.md
describes, so the app's setup sheet can be exercised against the real HTTP
path. The only password the fake accepts is "test-password-1"; it decrypts the
password with openssl and never logs it.
"""

import argparse
import hashlib
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SERVICE = "urn:Belkin:service:basicevent:1"
WIFI_SERVICE = "urn:Belkin:service:WiFiSetup:1"
META_SERVICE = "urn:Belkin:service:metainfo:1"
ENV_NS = "http://schemas.xmlsoap.org/soap/envelope/"
ENCODING_STYLE = "http://schemas.xmlsoap.org/soap/encoding/"

ENVELOPE_HEAD = (
    '<?xml version="1.0" encoding="utf-8"?>'
    f'<s:Envelope xmlns:s="{ENV_NS}" s:encodingStyle="{ENCODING_STYLE}"><s:Body>'
)
ENVELOPE_TAIL = "</s:Body></s:Envelope>"

SETUP_XML = """<?xml version="1.0" encoding="utf-8"?>
<root xmlns="urn:Belkin:device-1-0">
<device>
<deviceType>urn:Belkin:device:crockpot:1</deviceType>
<friendlyName>Fake Crock-Pot</friendlyName>
<manufacturer>Belkin International Inc.</manufacturer>
<modelName>Crock-Pot Smart Slow Cooker</modelName>
<UDN>uuid:Crockpot-1_0-FAKE00000001</UDN>
</device>
</root>"""

# Made-up device identity for setup mode, matching the tests.
MAC = "94103EA1B2C3"
SERIAL = "221445K0100000"
FIRMWARE = "WeMo_WW_2.00.2769.PVT"
RIGHT_PASSWORD = "test-password-1"

# The networks the fake reports while in setup mode.
NETWORKS = [
    {"ssid": "Test Home IOT", "channel": "1", "signal": 88, "auth": "WPA2PSK", "encrypt": "AES"},
    {"ssid": "Test Home", "channel": "6", "signal": 80, "auth": "WPA1PSKWPA2PSK", "encrypt": "TKIPAES"},
    {"ssid": "Cafe Open", "channel": "11", "signal": 30, "auth": "OPEN", "encrypt": "NONE"},
    {"ssid": "Too New", "channel": "1", "signal": 90, "auth": "Unknown", "encrypt": "Unknown"},
]

AP_LIST_TEXT = (
    "Page:1/1/4$\n"
    "Test Home IOT|1|88|WPA2PSK/AES,\n"
    "Test Home|6|80|WPA1PSKWPA2PSK/TKIPAES,\n"
    "Cafe Open|11|30|OPEN/NONE,\n"
    "Too New|1|90|Unknown,"
)

META_INFO_TEXT = f"{MAC}|{SERIAL}|Plugin Device|{FIRMWARE}|WeMo.SlowCooker.000|Crockpot"

# AES-128-CBC key and IV for the password, derived exactly as PROTOCOL.md says.
_DEVICE_KEY = MAC[:6] + SERIAL + MAC[6:]
AES_KEY_HEX = hashlib.md5((_DEVICE_KEY + _DEVICE_KEY[:8]).encode("utf-8")).hexdigest()
AES_IV_HEX = _DEVICE_KEY[:16].encode("utf-8").hex()

HEX_DIGITS = set("0123456789abcdefABCDEF")


def fault_xml(description):
    return (
        ENVELOPE_HEAD
        + "<s:Fault><faultcode>s:Client</faultcode>"
        + f"<faultstring>{description}</faultstring>"
        + '<detail><UPnPError xmlns="urn:schemas-upnp-org:control-1-0">'
        + "<errorCode>401</errorCode><errorDescription>Invalid Action</errorDescription>"
        + "</UPnPError></detail></s:Fault>"
        + ENVELOPE_TAIL
    )


def state_response(mode, time_val, cooked_time):
    return (
        ENVELOPE_HEAD
        + f'<u:GetCrockpotStateResponse xmlns:u="{SERVICE}">'
        + f"<mode>{mode}</mode><time>{time_val}</time><cookedTime>{cooked_time}</cookedTime>"
        + "</u:GetCrockpotStateResponse>"
        + ENVELOPE_TAIL
    )


def set_response():
    return (
        ENVELOPE_HEAD
        + f'<u:SetCrockpotStateResponse xmlns:u="{SERVICE}"></u:SetCrockpotStateResponse>'
        + ENVELOPE_TAIL
    )


def wifi_response(action, inner=""):
    return (
        ENVELOPE_HEAD
        + f'<u:{action}Response xmlns:u="{WIFI_SERVICE}">{inner}</u:{action}Response>'
        + ENVELOPE_TAIL
    )


def meta_response(action, inner=""):
    return (
        ENVELOPE_HEAD
        + f'<u:{action}Response xmlns:u="{META_SERVICE}">{inner}</u:{action}Response>'
        + ENVELOPE_TAIL
    )


def local_name(tag):
    return tag.rsplit("}", 1)[-1]


def find_local(root, name):
    for element in root.iter():
        if local_name(element.tag) == name:
            return element
    return None


def decrypt_password(ciphertext):
    """Decrypts the cooker's weak AES-128-CBC password. Never logs it."""
    try:
        result = subprocess.run(
            ["openssl", "enc", "-d", "-aes-128-cbc", "-K", AES_KEY_HEX, "-iv", AES_IV_HEX, "-base64", "-A"],
            input=ciphertext.encode("utf-8"),
            capture_output=True,
            timeout=10,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if result.returncode != 0:
        return None
    return result.stdout


def check_password(password, fmt):
    """Returns (ok, plaintext_bytes).

    `fmt` is "lengths" (two hex length bytes required), "plain" (forbidden) or
    "either" (optional). The length bytes are verified whenever present.
    """
    cipher = password
    suffix = None
    if len(password) >= 4 and all(c in HEX_DIGITS for c in password[-4:]):
        cipher = password[:-4]
        suffix = password[-4:]

    if fmt == "lengths" and suffix is None:
        return False, None
    if fmt == "plain" and suffix is not None:
        return False, None

    plaintext = decrypt_password(cipher)
    if plaintext is None:
        return False, None

    if suffix is not None:
        value = int(suffix, 16)
        if (value >> 8) != len(cipher) or (value & 0xFF) != len(plaintext):
            return False, None

    return True, plaintext


class Cooker:
    """In-memory cooker with the semantics from PROTOCOL.md."""

    def __init__(self):
        self.lock = threading.Lock()
        self.mode = 0
        self.time = 0
        self.cooked_time = 0
        self.setup_correct = False
        self.setup_polls = 0

    def get(self):
        with self.lock:
            return self.mode, self.time, self.cooked_time

    def set(self, mode, time_val):
        with self.lock:
            self.mode = mode
            # 1500 is the "no timer" sentinel: it leaves the timer unchanged.
            if time_val != 1500:
                self.time = time_val
            self.cooked_time = int(time.time())

    def record_connect(self, correct):
        with self.lock:
            self.setup_correct = correct
            self.setup_polls = 0

    def network_status(self):
        with self.lock:
            if not self.setup_correct:
                return "0"
            self.setup_polls += 1
            if self.setup_polls == 1:
                return "0"
            if self.setup_polls == 2:
                return "3"
            return "1"

    def reset_setup(self):
        with self.lock:
            self.setup_correct = False
            self.setup_polls = 0


class Handler(BaseHTTPRequestHandler):
    cooker = None
    flags = None

    def log_message(self, fmt, *args):
        # Suppress the default stderr logging; we log requests ourselves.
        pass

    def _log(self, message):
        print(message, flush=True)

    def _reply(self, status, body):
        self.send_response(status)
        self.send_header("Content-Type", 'text/xml; charset="utf-8"')
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _fault(self, description):
        self._reply(500, fault_xml(description).encode("utf-8"))

    def _slow(self):
        if self.flags["slow"]:
            time.sleep(self.flags["slow"])

    def do_GET(self):
        self._log(f"GET {self.path}")
        if self.path != "/setup.xml":
            self.send_error(404)
            return
        self._slow()
        self._reply(200, SETUP_XML.encode("utf-8"))

    def do_POST(self):
        soapaction = self.headers.get("SOAPACTION", "")
        action = soapaction.rsplit("#", 1)[-1].strip().strip('"')
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length)
        self._log(f"POST {self.path} SOAPACTION={soapaction}")

        if self.path == "/upnp/control/basicevent1":
            self._handle_basicevent(action, raw)
        elif self.path in ("/upnp/control/WiFiSetup1", "/upnp/control/metainfo1"):
            if not self.flags["setup_mode"]:
                self.send_error(404)
                return
            self._handle_setup(self.path, action, raw)
        else:
            self.send_error(404)

    def _handle_basicevent(self, action, raw):
        if action == "GetCrockpotState":
            self._slow()
            if self.flags["fail_reads"]:
                self._fault("Simulated read failure")
                return
            mode, time_val, cooked = self.cooker.get()
            self._log(f"  -> mode={mode} time={time_val} cookedTime={cooked}")
            self._reply(200, state_response(mode, time_val, cooked).encode("utf-8"))
            return

        if action == "SetCrockpotState":
            try:
                root = ET.fromstring(raw)
            except ET.ParseError:
                self._fault("Malformed request")
                return
            mode_el = find_local(root, "mode")
            time_el = find_local(root, "time")
            if mode_el is None or time_el is None:
                self._fault("Missing mode or time")
                return
            try:
                mode = int((mode_el.text or "").strip())
                time_val = int((time_el.text or "").strip())
            except ValueError:
                self._fault("Non-numeric mode or time")
                return

            self._log(f"  set mode={mode} time={time_val}")
            self._slow()
            if self.flags["fault_sets"]:
                self._fault("Simulated set fault")
                return
            if self.flags["ignore_sets"]:
                # The realistic failure: the cooker answers 200 but does not apply
                # the requested change.
                self._log("  -> ignored (returned success)")
                self._reply(200, set_response().encode("utf-8"))
                return
            self.cooker.set(mode, time_val)
            if self.flags["drop_set_replies"]:
                # Apply the set, then close the connection with no reply at all.
                self._log("  -> applied, dropping reply")
                self.close_connection = True
                return
            self._reply(200, set_response().encode("utf-8"))
            return

        self._slow()
        self._fault(f"Unknown action: {action}")

    def _handle_setup(self, path, action, raw):
        if path == "/upnp/control/WiFiSetup1":
            if action == "GetApList":
                self._slow()
                self._reply(200, wifi_response("GetApList", f"<ApList>{AP_LIST_TEXT}</ApList>").encode("utf-8"))
                return
            if action == "ConnectHomeNetwork":
                self._setup_connect(raw)
                return
            if action == "GetNetworkStatus":
                self._slow()
                status = self.cooker.network_status()
                self._reply(200, wifi_response("GetNetworkStatus", f"<NetworkStatus>{status}</NetworkStatus>").encode("utf-8"))
                return
            if action == "CloseSetup":
                self._slow()
                self.cooker.reset_setup()
                self._reply(200, wifi_response("CloseSetup").encode("utf-8"))
                return
        elif path == "/upnp/control/metainfo1":
            if action == "GetMetaInfo":
                self._slow()
                self._reply(200, meta_response("GetMetaInfo", f"<MetaInfo>{META_INFO_TEXT}</MetaInfo>").encode("utf-8"))
                return

        self._slow()
        self._fault(f"Unknown action: {action}")

    def _setup_connect(self, raw):
        try:
            root = ET.fromstring(raw)
        except ET.ParseError:
            self._fault("Malformed request")
            return

        def text_of(name):
            element = find_local(root, name)
            return (element.text or "").strip() if element is not None else ""

        ssid = text_of("ssid")
        encrypt = text_of("encrypt")
        password = text_of("password")

        self._slow()

        network = next((n for n in NETWORKS if n["ssid"] == ssid), None)
        if network is None:
            self._log("password wrong")
            self.cooker.record_connect(False)
            self._reply(200, wifi_response("ConnectHomeNetwork", "PairingStatus").encode("utf-8"))
            return

        if network["encrypt"] == "NONE":
            self._log("password correct")
            self.cooker.record_connect(True)
            self._reply(200, wifi_response("ConnectHomeNetwork", "PairingStatus").encode("utf-8"))
            return

        ok, plaintext = check_password(password, self.flags["setup_format"])
        if ok and plaintext == RIGHT_PASSWORD.encode("utf-8"):
            self._log("password correct")
            self.cooker.record_connect(True)
        else:
            self._log("password wrong")
            self.cooker.record_connect(False)
        self._reply(200, wifi_response("ConnectHomeNetwork", "PairingStatus").encode("utf-8"))


def self_test(port, flags):
    """Exercises the running server the same way the app does and returns 0 on success."""
    base = f"http://127.0.0.1:{port}"

    def soap_body(inner):
        return ENVELOPE_HEAD + inner + ENVELOPE_TAIL

    get_body = soap_body(f'<u:GetCrockpotState xmlns:u="{SERVICE}"></u:GetCrockpotState>')
    set_body = soap_body(
        f'<u:SetCrockpotState xmlns:u="{SERVICE}"><mode>51</mode><time>90</time></u:SetCrockpotState>'
    )
    set_sentinel_body = soap_body(
        f'<u:SetCrockpotState xmlns:u="{SERVICE}"><mode>52</mode><time>1500</time></u:SetCrockpotState>'
    )

    def make_request(path, body, action, service):
        request = urllib.request.Request(
            base + path,
            data=body.encode("utf-8"),
            method="POST",
        )
        request.add_header("Content-Type", 'text/xml; charset="utf-8"')
        request.add_header("SOAPACTION", f'"{service}#{action}"')
        return request

    def post(body, action):
        return urllib.request.urlopen(make_request("/upnp/control/basicevent1", body, action, SERVICE), timeout=5).read().decode("utf-8")

    def expect_fault(body, action, label):
        try:
            urllib.request.urlopen(make_request("/upnp/control/basicevent1", body, action, SERVICE), timeout=5)
        except urllib.error.HTTPError as error:
            if error.code == 500:
                print(f"  ok: {label} returned a fault", flush=True)
                return
            raise
        raise SystemExit(f"FAIL: {label} did not return a fault")

    def expect_dropped(body, action, label):
        try:
            urllib.request.urlopen(make_request("/upnp/control/basicevent1", body, action, SERVICE), timeout=5)
        except (urllib.error.URLError, ConnectionError, OSError):
            print(f"  ok: {label} dropped the reply", flush=True)
            return
        raise SystemExit(f"FAIL: {label} did not drop the reply")

    setup = urllib.request.urlopen(base + "/setup.xml", timeout=5).read().decode("utf-8")
    lowered = setup.lower()
    assert "belkin" in lowered and "crockpot" in lowered, "setup.xml does not mention Belkin crockpot"
    print("  ok: setup.xml served", flush=True)

    if flags["fail_reads"]:
        expect_fault(get_body, "GetCrockpotState", "--fail-reads")
    else:
        state = post(get_body, "GetCrockpotState")
        assert "<mode>0</mode>" in state, f"unexpected initial state: {state}"
        print("  ok: GetCrockpotState served", flush=True)

        if flags["fault_sets"]:
            expect_fault(set_body, "SetCrockpotState", "--fault-sets")
        elif flags["ignore_sets"]:
            post(set_body, "SetCrockpotState")
            state = post(get_body, "GetCrockpotState")
            assert "<mode>0</mode>" in state, f"--ignore-sets applied the set: {state}"
            print("  ok: --ignore-sets returned success without applying", flush=True)
        elif flags["drop_set_replies"]:
            expect_dropped(set_body, "SetCrockpotState", "--drop-set-replies")
            state = post(get_body, "GetCrockpotState")
            assert "<mode>51</mode>" in state and "<time>90</time>" in state, f"dropped set not applied: {state}"
            print("  ok: --drop-set-replies applied the set and dropped the reply", flush=True)
        else:
            post(set_body, "SetCrockpotState")
            state = post(get_body, "GetCrockpotState")
            assert "<mode>51</mode>" in state and "<time>90</time>" in state, f"set not applied: {state}"
            # A set with time 1500 must leave the timer unchanged.
            post(set_sentinel_body, "SetCrockpotState")
            state = post(get_body, "GetCrockpotState")
            assert "<mode>52</mode>" in state and "<time>90</time>" in state, f"1500 changed timer: {state}"
            print("  ok: SetCrockpotState applied, 1500 left the timer unchanged", flush=True)

    if flags["setup_mode"]:
        self_test_setup(base, flags["setup_format"])

    if flags["slow"]:
        print(f"  ok: --slow {flags['slow']} applied to each response", flush=True)

    print("SELF TEST PASSED", flush=True)
    return 0


def self_test_setup(base, fmt):
    def post_soap(path, service, action, body):
        request = urllib.request.Request(base + path, data=body.encode("utf-8"), method="POST")
        request.add_header("Content-Type", 'text/xml; charset="utf-8"')
        request.add_header("SOAPACTION", f'"{service}#{action}"')
        return urllib.request.urlopen(request, timeout=5).read().decode("utf-8")

    def wifi_soap(action, args=""):
        return ENVELOPE_HEAD + f'<u:{action} xmlns:u="{WIFI_SERVICE}">{args}</u:{action}>' + ENVELOPE_TAIL

    def meta_soap(action):
        return ENVELOPE_HEAD + f'<u:{action} xmlns:u="{META_SERVICE}"></u:{action}>' + ENVELOPE_TAIL

    def encrypt_password(password, append_lengths):
        plain = password.encode("utf-8")
        result = subprocess.run(
            ["openssl", "enc", "-aes-128-cbc", "-K", AES_KEY_HEX, "-iv", AES_IV_HEX, "-base64", "-A"],
            input=plain,
            capture_output=True,
            timeout=10,
        )
        if result.returncode != 0:
            raise SystemExit("FAIL: could not encrypt the test password")
        cipher = result.stdout.decode("utf-8").strip()
        if append_lengths:
            cipher += f"{len(cipher):02x}{len(plain):02x}"
        return cipher

    def connect_body(ssid, auth, password, encrypt, channel):
        args = f"<ssid>{ssid}</ssid><auth>{auth}</auth><password>{password}</password><encrypt>{encrypt}</encrypt><channel>{channel}</channel>"
        return wifi_soap("ConnectHomeNetwork", args)

    def connect(ssid, password_cipher):
        post_soap("/upnp/control/WiFiSetup1", WIFI_SERVICE, "ConnectHomeNetwork", connect_body(ssid, "WPA2PSK", password_cipher, "AES", "1"))

    def poll_status():
        response = post_soap("/upnp/control/WiFiSetup1", WIFI_SERVICE, "GetNetworkStatus", wifi_soap("GetNetworkStatus"))
        for value in ("0", "1", "2", "3"):
            if f"<NetworkStatus>{value}</NetworkStatus>" in response:
                return value
        raise SystemExit(f"FAIL: no NetworkStatus in {response}")

    def close_setup():
        post_soap("/upnp/control/WiFiSetup1", WIFI_SERVICE, "CloseSetup", wifi_soap("CloseSetup"))

    def expect_join(ssid, password_cipher, label):
        connect(ssid, password_cipher)
        seen = [poll_status(), poll_status(), poll_status()]
        assert seen == ["0", "3", "1"], f"{label}: expected 0,3,1 got {seen}"
        print(f"  ok: {label} joined (0 -> 3 -> 1)", flush=True)

    def expect_stays(ssid, password_cipher, label):
        connect(ssid, password_cipher)
        seen = [poll_status(), poll_status(), poll_status()]
        assert all(value == "0" for value in seen), f"{label}: expected all 0 got {seen}"
        print(f"  ok: {label} stayed 0", flush=True)

    ap = post_soap("/upnp/control/WiFiSetup1", WIFI_SERVICE, "GetApList", wifi_soap("GetApList"))
    for ssid in ("Test Home IOT", "Test Home", "Cafe Open", "Too New"):
        assert ssid in ap, f"GetApList missing {ssid}: {ap}"
    print("  ok: GetApList served all networks", flush=True)

    meta = post_soap("/upnp/control/metainfo1", META_SERVICE, "GetMetaInfo", meta_soap("GetMetaInfo"))
    assert MAC in meta and SERIAL in meta and FIRMWARE in meta, f"GetMetaInfo wrong: {meta}"
    print("  ok: GetMetaInfo served the device info", flush=True)

    right_lengths = encrypt_password(RIGHT_PASSWORD, True)
    right_plain = encrypt_password(RIGHT_PASSWORD, False)
    wrong = encrypt_password("wrong-password-1", fmt != "plain")

    if fmt in ("lengths", "either"):
        expect_join("Test Home IOT", right_lengths, f"correct password (--setup-format {fmt}, lengths)")
        close_setup()
    else:
        expect_stays("Test Home IOT", right_lengths, f"lengths rejected (--setup-format {fmt})")
        close_setup()

    if fmt in ("plain", "either"):
        expect_join("Test Home IOT", right_plain, f"correct password (--setup-format {fmt}, plain)")
        close_setup()
    else:
        expect_stays("Test Home IOT", right_plain, f"plain rejected (--setup-format {fmt})")
        close_setup()

    expect_stays("Test Home IOT", wrong, "wrong password")
    close_setup()


def main():
    parser = argparse.ArgumentParser(description="Fake WeMo Crock-Pot for testing.")
    parser.add_argument("--port", type=int, default=49153, help="Port to listen on (default 49153).")
    parser.add_argument("--fail-reads", action="store_true", help="Return a SOAP fault for GetCrockpotState.")
    parser.add_argument("--ignore-sets", action="store_true", help="Return a normal success for SetCrockpotState but don't apply it.")
    parser.add_argument("--fault-sets", action="store_true", help="Return a SOAP fault for SetCrockpotState and don't apply it.")
    parser.add_argument("--drop-set-replies", action="store_true", help="Apply SetCrockpotState, then close the connection with no reply.")
    parser.add_argument("--slow", type=float, default=0, help="Sleep N seconds before each response.")
    parser.add_argument("--setup-mode", action="store_true", help="Also serve the Wi-Fi setup actions (WiFiSetup1 and metainfo1).")
    parser.add_argument(
        "--setup-format",
        choices=["lengths", "plain", "either"],
        default="either",
        help="Whether ConnectHomeNetwork requires, forbids or accepts the two length bytes (default either).",
    )
    parser.add_argument("--self-test", action="store_true", help="Start the server, exercise it, and exit.")
    args = parser.parse_args()

    Handler.cooker = Cooker()
    Handler.flags = {
        "fail_reads": args.fail_reads,
        "ignore_sets": args.ignore_sets,
        "fault_sets": args.fault_sets,
        "drop_set_replies": args.drop_set_replies,
        "slow": args.slow,
        "setup_mode": args.setup_mode,
        "setup_format": args.setup_format,
    }

    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(f"Fake Crock-Pot listening on http://127.0.0.1:{args.port}/setup.xml", flush=True)
    print(
        f"  fail_reads={args.fail_reads} ignore_sets={args.ignore_sets} "
        f"fault_sets={args.fault_sets} drop_set_replies={args.drop_set_replies} slow={args.slow}",
        flush=True,
    )
    if args.setup_mode:
        print(f"  setup_mode=on setup_format={args.setup_format}", flush=True)

    if args.self_test:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            code = self_test(args.port, Handler.flags)
        finally:
            server.shutdown()
            server.server_close()
        sys.exit(code)

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopping.", flush=True)
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
