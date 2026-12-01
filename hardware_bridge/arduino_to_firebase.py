#!/usr/bin/env python3
"""
Reads live Serial output from the WorkGuard ESP32 hardware (Machine Monitoring
+ Watch/OLED device) on the hardware laptop and pushes Machine, Safety, and
live RFID presence (Yes/No) to Firebase Realtime Database (RTDB).

RFID behavior:
- When a tag is scanned near the RC522 reader, sets Workers/Worker_01:
  RFID_Present = True, Status = "Yes", UID = "49:9E:2E:06", Access = "Granted"/"Denied"
- When no tag is detected within --rfid-timeout seconds (default: 4s), sets:
  RFID_Present = False, Status = "No", UID = "None", Access = "No"
"""

import argparse
import json
import os
import re
import sys
import time
from datetime import datetime, timezone

import requests
import serial
import serial.tools.list_ports

DEFAULT_FIREBASE_URL = "https://work-guard-f54e7-default-rtdb.firebaseio.com"

KNOWN_RFID_NAMES = {
    "49:9E:2E:06": "Zayan",
}


def auto_detect_port() -> str | None:
    ports = list(serial.tools.list_ports.comports())
    for port in ports:
        desc = (port.description or "").lower()
        if any(k in desc for k in ("cp210", "ch340", "esp32", "arduino", "usb serial", "ttyacm", "ttyusb")):
            return port.device
    return ports[0].device if ports else None


def format_uid(raw_uid: str) -> str:
    cleaned = re.sub(r"[^0-9A-Fa-f]", "", raw_uid).upper()
    if len(cleaned) >= 2 and len(cleaned) % 2 == 0:
        return ":".join(cleaned[i : i + 2] for i in range(0, len(cleaned), 2))
    return raw_uid.strip().upper()


class TelemetryAggregator:
    """Accumulates ESP32 Serial blocks and tracks live RFID tag presence."""

    def __init__(self, worker_key: str = "Worker_01", zone: str = "Zone 1", rfid_timeout: float = 4.0) -> None:
        self.worker_key = worker_key
        self.zone = zone
        self.rfid_timeout = rfid_timeout

        self.machine: dict = {}
        self.safety: dict = {"SOS": False, "Alert": "None"}
        self.worker: dict = {
            "Zone": zone,
            "RFID_Present": False,
            "Status": "No",
            "UID": "None",
            "Name": "None",
            "Access": "No",
        }
        self.last_rfid_seen_monotonic: float = 0.0
        self.dirty = False

    def _clear_rfid_if_expired(self) -> bool:
        """If tag is no longer near the reader, mark RFID_Present = False / Status = 'No'."""
        if self.worker.get("RFID_Present") and (time.monotonic() - self.last_rfid_seen_monotonic > self.rfid_timeout):
            self.worker = {
                "Zone": self.zone,
                "RFID_Present": False,
                "Status": "No",
                "UID": "None",
                "Name": "None",
                "Access": "No",
            }
            self.dirty = True
            return True
        return False

    def feed_line(self, line: str) -> bool:
        line = line.strip()
        if not line:
            return False

        now_iso = datetime.now(timezone.utc).isoformat()

        # 1. JSON line fallback
        if line.startswith("{") and line.endswith("}"):
            try:
                data = json.loads(line)
                if isinstance(data, dict):
                    sensors = data.get("sensors") if isinstance(data.get("sensors"), dict) else data
                    if "temperature" in sensors or "temp" in sensors:
                        self.machine["Temperature"] = sensors.get("temperature", sensors.get("temp"))
                    if "gas_value" in sensors or "gas" in sensors:
                        self.machine["Gas"] = sensors.get("gas_value", sensors.get("gas"))
                    if "current" in sensors:
                        self.machine["Current"] = sensors["current"]
                    self.machine["Updated_At"] = now_iso
                    self.dirty = True
                    return True
            except json.JSONDecodeError:
                pass

        # 2. Machine Monitoring ESP32 lines
        if m := re.match(r"Object Temperature:\s*(-?\d+(?:\.\d+)?)", line, re.I):
            self.machine["Temperature"] = float(m.group(1))
            self.machine["Updated_At"] = now_iso
            self.dirty = True
            return False

        if m := re.match(r"Ambient Temperature:\s*(-?\d+(?:\.\d+)?)", line, re.I):
            self.machine["AmbientTemperature"] = float(m.group(1))
            self.dirty = True
            return False

        if m := re.match(r"Gas Sensor Reading:\s*(-?\d+(?:\.\d+)?)", line, re.I):
            gas_val = int(float(m.group(1)))
            self.machine["Gas"] = gas_val
            self.machine["Status"] = "Warning" if gas_val > 1500 else "Normal"
            self.machine["Updated_At"] = now_iso
            self._clear_rfid_if_expired()
            self.dirty = True
            return True  # end of 1-second sensor block -> flush now

        # 3. RFID lines (present only when tag is near reader)
        if m := re.match(r"UID:\s*([0-9A-Fa-f:\s]+)", line, re.I):
            uid = format_uid(m.group(1))
            self.last_rfid_seen_monotonic = time.monotonic()
            self.worker["RFID_Present"] = True
            self.worker["Status"] = "Yes"
            self.worker["UID"] = uid
            self.worker["Name"] = KNOWN_RFID_NAMES.get(uid, self.worker.get("Name", "Worker"))
            self.worker["Zone"] = self.zone
            self.worker["Last_Seen"] = now_iso
            self.dirty = True
            return False

        if "ACCESS PERMITTED" in line.upper():
            self.last_rfid_seen_monotonic = time.monotonic()
            self.worker["RFID_Present"] = True
            self.worker["Status"] = "Yes"
            self.worker["Access"] = "Granted"
            self.worker["Last_Seen"] = now_iso
            self.dirty = True
            return True

        if m := re.match(r"WELCOME\s+(.+)", line, re.I):
            self.worker["Name"] = m.group(1).strip().title()
            self.dirty = True
            return True

        if "ACCESS DENIED" in line.upper() or "UNAUTHORIZED USER" in line.upper():
            self.last_rfid_seen_monotonic = time.monotonic()
            self.worker["RFID_Present"] = True
            self.worker["Status"] = "Yes"
            self.worker["Access"] = "Denied"
            self.worker["Last_Seen"] = now_iso
            self.dirty = True
            return True

        # 4. Watch Device SOS line
        if "SOS ALERT SCREEN" in line.upper():
            self.safety["SOS"] = True
            self.safety["Alert"] = "SOS Emergency Alert"
            self.dirty = True
            return True

        return False

    def check_timeout_flush(self) -> bool:
        return self._clear_rfid_if_expired()

    def build_patch(self) -> dict:
        patch: dict = {}
        if self.machine:
            patch["Machine"] = self.machine
        if self.worker:
            patch["Workers"] = {self.worker_key: self.worker}
        if self.safety:
            patch["Safety"] = self.safety
        return patch


def patch_firebase(session: requests.Session, root_endpoint: str, payload: dict) -> None:
    resp = session.patch(root_endpoint, json=payload, timeout=5)
    resp.raise_for_status()


def main() -> int:
    parser = argparse.ArgumentParser(description="Push ESP32 Serial telemetry + live RFID presence to Firebase RTDB")
    parser.add_argument(
        "--firebase-url",
        default=os.environ.get("FIREBASE_DB_URL", DEFAULT_FIREBASE_URL),
        help=f"Firebase RTDB URL (default: {DEFAULT_FIREBASE_URL})",
    )
    parser.add_argument("--worker-key", default="Worker_01", help="Worker key in Firebase (default: Worker_01)")
    parser.add_argument("--zone", default="Zone 1", help="Zone label (default: Zone 1)")
    parser.add_argument("--rfid-timeout", type=float, default=4.0, help="Seconds without tag scan before showing 'No' (default: 4.0)")
    parser.add_argument("--port", default=None, help="Serial port (e.g. COM3 or /dev/ttyUSB0)")
    parser.add_argument("--baud", type=int, default=115200, help="Serial baud rate (default: 115200)")
    parser.add_argument("--auth", default=os.environ.get("FIREBASE_AUTH", ""), help="Optional RTDB auth token/secret")
    args = parser.parse_args()

    port = args.port or auto_detect_port()
    if not port:
        print("Error: No serial port detected. Pass --port COM3 (Windows) or --port /dev/ttyUSB0 (Linux).", file=sys.stderr)
        return 1

    base = args.firebase_url.rstrip("/")
    root_endpoint = f"{base}/.json"
    if args.auth:
        root_endpoint += f"?auth={args.auth}"

    print(f"Connecting to ESP32 on {port} @ {args.baud} baud...")
    print(f"Pushing Machine / Safety / RFID (Yes/No) updates to {base}/")

    session = requests.Session()
    agg = TelemetryAggregator(worker_key=args.worker_key, zone=args.zone, rfid_timeout=args.rfid_timeout)

    # Initialize Firebase with RFID = No on startup
    try:
        patch_firebase(session, root_endpoint, {"Workers": {args.worker_key: agg.worker}})
        print(f"[RFID] No (waiting for tag near reader)")
    except Exception as exc:
        print(f"Warning on initial sync: {exc}", file=sys.stderr)

    with serial.Serial(port, args.baud, timeout=1) as ser:
        time.sleep(1.5)
        while True:
            try:
                raw_bytes = ser.readline()
                should_flush = False
                if raw_bytes:
                    line = raw_bytes.decode("utf-8", errors="ignore").strip()
                    if line:
                        should_flush = agg.feed_line(line)

                if agg.check_timeout_flush():
                    should_flush = True

                if should_flush and agg.dirty:
                    payload = agg.build_patch()
                    patch_firebase(session, root_endpoint, payload)
                    agg.dirty = False
                    rfid_status = (
                        f"Yes ({agg.worker['UID']} - {agg.worker['Name']})"
                        if agg.worker.get("RFID_Present")
                        else "No"
                    )
                    print(f"[Firebase] RFID: {rfid_status} | Machine: {agg.machine}")
            except KeyboardInterrupt:
                print("\nStopped by user.")
                return 0
            except Exception as exc:
                print(f"Warning: {exc}", file=sys.stderr)
                time.sleep(1)


if __name__ == "__main__":
    raise SystemExit(main())
