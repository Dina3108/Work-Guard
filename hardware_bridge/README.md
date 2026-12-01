# Arduino / ESP32 Laptop → Firebase → WorkGuard Mobile App

This folder contains the bridge script to run on the **laptop connected to your ESP32 hardware**. It reads your ESP32 Serial output (`115200` baud) and pushes **Machine** and **Safety** telemetry to **Firebase Realtime Database** (`https://work-guard-f54e7-default-rtdb.firebaseio.com/`), where the WorkGuard Flutter app fetches and displays it in real time.

## 1. Enable Firebase Realtime Database
1. Open your project: https://console.firebase.google.com/u/0/project/work-guard-f54e7/overview
2. Go to **Build → Realtime Database → Create Database** and start in **Test mode**.

## 2. Run the Uploader on the Hardware Laptop
```bash
cd hardware_bridge
pip install -r requirements.txt
python arduino_to_firebase.py
```
(It defaults to `https://work-guard-f54e7-default-rtdb.firebaseio.com` and `115200` baud, and auto-detects your ESP32 USB port. You can override with `--port COM3` on Windows or `--port /dev/ttyUSB0` on Linux.)

## 3. What It Parses Automatically
From your **Machine Monitoring ESP32** and **Watch Device ESP32-C3** Serial output:
- `Object Temperature:` → `Machine/Temperature`
- `Ambient Temperature:` → `Machine/AmbientTemperature`
- `Gas Sensor Reading:` → `Machine/Gas` & `Machine/Status`
- `SOS Alert Screen` → `Safety/SOS`, `Safety/Alert`

## 4. View in the Mobile App
Open the **WorkGuard** app → **Dashboard**. It is pre-configured for `https://work-guard-f54e7-default-rtdb.firebaseio.com` and streams `Machine` and `Safety` updates live.
