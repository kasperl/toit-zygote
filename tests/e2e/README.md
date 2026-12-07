# Hardware end-to-end tests

These containers verify `toit-zygote` on real ESP32 hardware.

## Files

- `e2e-app.toit` and `e2e-setup.toit`: device-under-test (DUT) containers.
  They log structured `[E2E]` lines to serial, store boot counts in a
  `ConfigStore`, and expose HTTP endpoints on port 8080 (`/status`,
  `POST /setup`, `POST /factory-reset`) while connected to WiFi.
- `probe.toit`: optional test client for a second ESP32 to join the DUT's
  setup access point and drive the portal over WiFi.

## 1. Build the DUT firmware (without Jaguar)

From the repository root:

```sh
make e2e-firmware
```

Flash via USB without baking WiFi credentials into the firmware, so the
device starts unconfigured:

```sh
toit tool firmware -e build/e2e-firmware.envelope flash --port /dev/ttyUSB0
```

To test the `open` or `standard` preset instead of `strict`, set
`e2e.level` on the envelope before flashing:

```sh
toit tool firmware -e build/e2e-firmware.envelope property set e2e.level open
```

## 2. Verification checklist

1. **First boot & setup:** Serial prints `[E2E] BOOT container=app ...`
   followed by setup mode starting (`[E2E] BOOT container=setup ...`).
   The device does not hang in `net.open`.
2. **Portal & setup code (`strict`):** Connect from a host/phone or
   `probe.toit` to `zygote-e2e-<mac4>` using the derived password.
   - GET `/?ssid=x&password=y` returns 405 and does not appear in logs.
   - Wrong setup code returns 403; 5 wrong codes return 429 until reboot.
   - Valid POST with wrong WiFi password returns 200 ("Connecting..."),
     fails STA connect, reopens AP, and shows "Could not connect to ...".
   - Valid POST with real WiFi credentials validates and reboots into app.
3. **App & ConfigStore:** Serial prints `[E2E] CONNECTED ip=<ip> boots=1`.
   `curl http://<ip>:8080/status` shows `"marker":"configured"`.
4. **OTA validation (F1):** Update firmware over the air:
   ```sh
   jag firmware update --exclude-jaguar build/e2e-firmware.envelope
   ```
   Verify `validation-pending` becomes `false` after connecting, and a
   subsequent power cycle stays on the new firmware instead of rolling back.
5. **Factory reset:**
   ```sh
   curl -X POST http://<ip>:8080/factory-reset
   ```
   Verify the device reboots straight into setup mode (`boots` is gone once
   re-provisioned: `boots=1`, and WiFi credentials were erased).
