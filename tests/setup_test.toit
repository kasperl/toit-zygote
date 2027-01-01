import expect show *
import net
import http
import monitor
import encoding.json
import system.firmware

import zygote.mode as mode
import zygote.setup as setup

// Uncommon ports, so that the test doesn't clash with other servers.
HTTP-PORT      ::= 28180
HTTP-POST-PORT ::= 28181

class FakeFirmwareConfig implements firmware.FirmwareConfig:
  entries_/Map
  constructor .entries_:
  operator [] key/string -> any:
    return entries_.get key
  ubjson -> ByteArray:
    return #[]

class MockAccessPoint:
  ssid/string
  rssi/int
  constructor .ssid .rssi:

read-body_ response/http.Response -> string:
  bytes := #[]
  while data := response.body.read:
    bytes += data
  return bytes.to-string

main:
  expect-null (mode.extract-firmware-wifi-ssid (FakeFirmwareConfig {:}))
  expect-equals "NestedNet" (mode.extract-firmware-wifi-ssid (FakeFirmwareConfig {
    "wifi": {"wifi.ssid": "NestedNet", "wifi.password": "secret"},
  }))
  expect-equals "FlatNet" (mode.extract-firmware-wifi-ssid (FakeFirmwareConfig {
    "wifi.ssid": "FlatNet",
  }))
  expect-equals "NestedNet" (mode.extract-firmware-wifi-ssid (FakeFirmwareConfig {
    "wifi": {"wifi.ssid": "NestedNet"},
    "wifi.ssid": "FlatNet",
  }))
  expect-equals "FlatNet" (mode.extract-firmware-wifi-ssid (FakeFirmwareConfig {
    "wifi": {"wifi.ssid": ""},
    "wifi.ssid": "FlatNet",
  }))
  expect-null (mode.extract-firmware-wifi-ssid (FakeFirmwareConfig {
    "wifi": "not-a-map",
  }))
  expect-null (mode.extract-firmware-wifi-ssid (FakeFirmwareConfig {
    "wifi": {"wifi.ssid": ""},
  }))
  expect-null (mode.extract-firmware-wifi-ssid (FakeFirmwareConfig {
    "wifi.ssid": "",
  }))

  expect (mode.is-missing-wifi-configuration-error "WIFI_CONNECT_FAILED: wifi ssid not provided")
  expect (not mode.is-missing-wifi-configuration-error "WIFI_CONNECT_FAILED: auth_fail")

  network := net.open
  access-points := [
    MockAccessPoint "MyNetwork" -50,
    MockAccessPoint "Other<script>alert(1)</script>" -70,
  ]

  // Start the HTTP server in a separate task on a fixed local port.
  submitted/Map? := null
  submitted-done := monitor.Latch
  server-task := task::
    submitted = setup.run-http network access-points --port=HTTP-PORT
    submitted-done.set null

  // Give the server a moment to start listening.
  sleep --ms=500

  client := http.Client network
  try:
    // The default index is served when no custom assets are bundled,
    // and it should list the scanned access points with HTML escaping.
    response := client.get --host="127.0.0.1" --port=HTTP-PORT --path="/"
    expect-equals 200 response.status-code
    expect-equals "close" (response.headers.single "Connection")
    body := read-body_ response
    expect (body.contains "Update WiFi settings")
    expect (body.contains "MyNetwork")
    expect (body.contains "Other&lt;script&gt;alert(1)&lt;/script&gt;")
    expect (not body.contains "<script>alert(1)</script>")

    // Apple captive-portal detection path serves index.html.
    response = client.get --host="127.0.0.1" --port=HTTP-PORT --path="/hotspot-detect.html"
    expect-equals 200 response.status-code
    expect ((read-body_ response).contains "Update WiFi settings")

    // The access-points endpoint exposes the cached scan as JSON.
    response = client.get --host="127.0.0.1" --port=HTTP-PORT --path="/access-points.json"
    expect-equals 200 response.status-code
    decoded := json.decode (read-body_ response).to-byte-array
    expect-equals 2 decoded.size
    expect-equals "MyNetwork" decoded[0]["ssid"]
    expect-equals -50 decoded[0]["rssi"]

    // Unknown resources return 404.
    response = client.get --host="127.0.0.1" --port=HTTP-PORT --path="/does-not-exist.txt"
    expect-equals 404 response.status-code
    read-body_ response

    // Submitting credentials via GET trims the SSID, preserves leading and
    // trailing spaces in the WPA2 password, and returns the confirmation page.
    response = client.get --host="127.0.0.1" --port=HTTP-PORT --path="/?ssid=%20MyNetwork%20&password=%20secret%20"
    expect-equals 200 response.status-code
    confirm-body := read-body_ response
    expect (confirm-body.contains "Connecting to MyNetwork...")

    // The client can have the whole response before the server is done.
    with-timeout --ms=5_000: submitted-done.get
  finally:
    client.close
    server-task.cancel

  expect-not-null submitted
  expect-equals "MyNetwork" submitted["ssid"]
  expect-equals " secret " submitted["password"]

  // Also test submitting credentials via POST application/x-www-form-urlencoded.
  submitted-post/Map? := null
  submitted-post-done := monitor.Latch
  server-task-post := task::
    submitted-post = setup.run-http network access-points --port=HTTP-POST-PORT
    submitted-post-done.set null

  sleep --ms=500

  client-post := http.Client network
  try:
    headers := http.Headers
    headers.set "Content-Type" "application/x-www-form-urlencoded"
    response := client-post.post "ssid=%20PostNet%20&password=p%2B1%20".to-byte-array
        --host="127.0.0.1"
        --port=HTTP-POST-PORT
        --path="/"
        --headers=headers
    expect-equals 200 response.status-code
    expect ((read-body_ response).contains "Connecting to PostNet...")
    with-timeout --ms=5_000: submitted-post-done.get
  finally:
    client-post.close
    network.close
    server-task-post.cancel

  expect-not-null submitted-post
  expect-equals "PostNet" submitted-post["ssid"]
  expect-equals "p+1 " submitted-post["password"]
