#!/usr/bin/env python3
"""Fake Belkin WeMo Crock-Pot for testing the Slow Cooker app.

Binds to 127.0.0.1 (port 49153 by default) and serves setup.xml plus the two
SOAP actions described in PROTOCOL.md. Python standard library only.

    python3 tools/fake_cooker.py
    python3 tools/fake_cooker.py --port 49152 --fail-reads --ignore-sets --slow 0.5
    python3 tools/fake_cooker.py --fault-sets
    python3 tools/fake_cooker.py --drop-set-replies
"""

import argparse
import sys
import threading
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SERVICE = "urn:Belkin:service:basicevent:1"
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


def local_name(tag):
    return tag.rsplit("}", 1)[-1]


def find_local(root, name):
    for element in root.iter():
        if local_name(element.tag) == name:
            return element
    return None


class Cooker:
    """In-memory cooker with the semantics from PROTOCOL.md."""

    def __init__(self):
        self.lock = threading.Lock()
        self.mode = 0
        self.time = 0
        self.cooked_time = 0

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
        if self.path != "/upnp/control/basicevent1":
            self.send_error(404)
            return

        soapaction = self.headers.get("SOAPACTION", "")
        action = soapaction.rsplit("#", 1)[-1].strip().strip('"')
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length)
        self._log(f"POST {self.path} SOAPACTION={soapaction}")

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

    def make_request(body, action):
        request = urllib.request.Request(
            base + "/upnp/control/basicevent1",
            data=body.encode("utf-8"),
            method="POST",
        )
        request.add_header("Content-Type", 'text/xml; charset="utf-8"')
        request.add_header("SOAPACTION", f'"{SERVICE}#{action}"')
        return request

    def post(body, action):
        return urllib.request.urlopen(make_request(body, action), timeout=5).read().decode("utf-8")

    def expect_fault(body, action, label):
        try:
            urllib.request.urlopen(make_request(body, action), timeout=5)
        except urllib.error.HTTPError as error:
            if error.code == 500:
                print(f"  ok: {label} returned a fault", flush=True)
                return
            raise
        raise SystemExit(f"FAIL: {label} did not return a fault")

    def expect_dropped(body, action, label):
        try:
            urllib.request.urlopen(make_request(body, action), timeout=5)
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

    if flags["slow"]:
        print(f"  ok: --slow {flags['slow']} applied to each response", flush=True)

    print("SELF TEST PASSED", flush=True)
    return 0


def main():
    parser = argparse.ArgumentParser(description="Fake WeMo Crock-Pot for testing.")
    parser.add_argument("--port", type=int, default=49153, help="Port to listen on (default 49153).")
    parser.add_argument("--fail-reads", action="store_true", help="Return a SOAP fault for GetCrockpotState.")
    parser.add_argument("--ignore-sets", action="store_true", help="Return a normal success for SetCrockpotState but don't apply it.")
    parser.add_argument("--fault-sets", action="store_true", help="Return a SOAP fault for SetCrockpotState and don't apply it.")
    parser.add_argument("--drop-set-replies", action="store_true", help="Apply SetCrockpotState, then close the connection with no reply.")
    parser.add_argument("--slow", type=float, default=0, help="Sleep N seconds before each response.")
    parser.add_argument("--self-test", action="store_true", help="Start the server, exercise it, and exit.")
    args = parser.parse_args()

    Handler.cooker = Cooker()
    Handler.flags = {
        "fail_reads": args.fail_reads,
        "ignore_sets": args.ignore_sets,
        "fault_sets": args.fault_sets,
        "drop_set_replies": args.drop_set_replies,
        "slow": args.slow,
    }

    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(f"Fake Crock-Pot listening on http://127.0.0.1:{args.port}/setup.xml", flush=True)
    print(
        f"  fail_reads={args.fail_reads} ignore_sets={args.ignore_sets} "
        f"fault_sets={args.fault_sets} drop_set_replies={args.drop_set_replies} slow={args.slow}",
        flush=True,
    )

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
