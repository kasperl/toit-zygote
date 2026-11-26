// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

/**
Optional probe program for a second ESP32 to test a DUT's captive portal
  over real WiFi without needing a host WiFi adapter.

Configure the target DUT and the WiFi credentials to provision via
  `firmware.config` or by editing the constants below, then run on the
  second ESP32 with `jag run tests/e2e/probe.toit`.
*/

import encoding.hex
import encoding.json
import encoding.url
import esp32
import expect show *
import http
import net.wifi

import zygote show derive-device-password derive-device-setup-code

import .config

TARGET-MAC ::= #[0x00, 0x00, 0x00, 0x00, 0x00, 0x00]  // Replace with DUT MAC.
TARGET-LEVEL ::= "strict"
PROVISION-SSID ::= "your-test-ssid"
PROVISION-PASSWORD ::= "your-test-password"

read-all response/http.Response -> string:
  bytes := #[]
  while chunk := response.body.read: bytes += chunk
  return bytes.to-string-non-throwing

main:
  mac-hex := hex.encode TARGET-MAC
  ap-ssid := "zygote-e2e-$(mac-hex[mac-hex.size - 4..])"
  ap-password := TARGET-LEVEL == "open"
      ? ""
      : (derive-device-password --key=E2E-TEST-KEY --id=TARGET-MAC)
  setup-code := TARGET-LEVEL == "strict"
      ? (derive-device-setup-code --key=E2E-TEST-KEY --id=TARGET-MAC)
      : null

  print "[PROBE] connecting to DUT AP $ap-ssid"
  network := wifi.open --ssid=ap-ssid --password=ap-password
  client := http.Client network
  try:
    host := network.address.stringify
    // The gateway on SoftAP is typically x.x.x.1.
    parts := host.split "."
    gateway := "$(parts[0]).$(parts[1]).$(parts[2]).1"

    r := client.get --host=gateway --port=80 --path="/"
    expect-equals 200 r.status-code
    body := read-all r
    expect (body.contains "Update WiFi settings")

    r = client.get --host=gateway --port=80 --path="/generate_204" --no-follow-redirects
    expect-equals 302 r.status-code

    r = client.get --host=gateway --port=80 --path="/portal.json"
    expect-equals 200 r.status-code
    portal-state := json.decode (read-all r).to-byte-array
    expect-equals (setup-code != null) portal-state["setup-code-required"]

    headers := http.Headers
    headers.set "Content-Type" "application/x-www-form-urlencoded"
    encoded-ssid := (url.encode PROVISION-SSID).to-string
    encoded-pw := (url.encode PROVISION-PASSWORD).to-string
    if setup-code:
      bad-form := "ssid=$encoded-ssid&password=$encoded-pw&setup-code=000000"
      bad := client.post bad-form.to-byte-array
          --host=gateway
          --port=80
          --path="/"
          --headers=headers
      expect-equals 403 bad.status-code
      read-all bad

    form := "ssid=$encoded-ssid&password=$encoded-pw"
    if setup-code: form += "&setup-code=$setup-code"
    ok := client.post form.to-byte-array --host=gateway --port=80 --path="/" --headers=headers
    expect-equals 200 ok.status-code
    expect ((read-all ok).contains "Connecting to")
    print "[PROBE] provisioning submitted successfully"
  finally:
    client.close
    network.close
