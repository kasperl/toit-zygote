// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import expect show *
import http
import monitor
import net
import net.tcp
import net.udp

import zygote show *
import zygote.mode as mode

import .fake-platform

class MockAccessPoint:
  ssid/string
  rssi/int
  constructor .ssid .rssi:

class FakeWifiDriver implements WifiDriver:
  ports/monitor.Channel := monitor.Channel 4
  scan-results/List := [MockAccessPoint "Home" -45]
  scan-throws/bool := false
  establish-throws/bool := false
  connect-outcomes/List := []  // List of booleans (true = connect succeeds).
  established-passwords/List := []
  connect-attempts/List := []

  scan channels/ByteArray -> List:
    if scan-throws: throw "SCAN_FAILED"
    return scan-results

  establish --ssid/string --password/string -> net.Interface:
    established-passwords.add password
    if establish-throws: throw "ESTABLISH_FAILED"
    return net.open

  listen-http network/net.Interface -> tcp.ServerSocket:
    socket := network.tcp-listen 0
    ports.send socket.local-address.port
    return socket

  open-dns network/net.Interface -> udp.Socket:
    return network.udp-open --port=0

  connect --ssid/string --password/string -> net.Interface:
    connect-attempts.add [ssid, password]
    ok := connect-outcomes.is-empty ? true : (connect-outcomes.remove --at=0)
    if not ok: throw "WIFI_CONNECT_FAILED: auth_fail"
    return net.open

post-form port/int body/string -> int:
  network := net.open
  client := http.Client network
  try:
    headers := http.Headers
    headers.set "Content-Type" "application/x-www-form-urlencoded"
    response := client.post body.to-byte-array
        --host="127.0.0.1"
        --port=port
        --path="/"
        --headers=headers
    while response.body.read: null
    return response.status-code
  finally:
    client.close
    network.close

get-body port/int path/string -> string:
  network := net.open
  client := http.Client network
  try:
    response := client.get --host="127.0.0.1" --port=port --path=path
    bytes := #[]
    while chunk := response.body.read: bytes += chunk
    return bytes.to-string-non-throwing
  finally:
    client.close
    network.close

main:
  test-not-in-setup-mode
  test-retry-after-failed-connect-and-validate
  test-timeout-when-already-configured
  test-establish-failure-recovers
  test-pending-factory-reset-returns

test-not-in-setup-mode:
  state := fake-state
  platform := fake-platform state
  driver := FakeWifiDriver
  driver.establish-throws = true
  config := SetupConfig --ssid="my-device" --security=SetupSecurity.open
  run-captive-portal-setup config --state=state --driver=driver --assets={:}
  expect-equals 0 platform.reboots
  expect-equals 0 driver.established-passwords.size

test-retry-after-failed-connect-and-validate:
  state := fake-state
  platform := fake-platform state
  platform.validation-pending = true
  state.run-setup
  // Simulate an already-validated device entering setup before OTA, then
  // testing firmware validation on connect.
  platform.validation-pending = false
  state.run-setup
  platform.validation-pending = true

  driver := FakeWifiDriver
  driver.scan-throws = true
  driver.connect-outcomes = [false, true]

  security := SetupSecurity.strict
      --password-provider=(:: "per-device-secret")
      --code-provider=(:: "654321")
  config := SetupConfig --ssid="my-device" --security=security --timeout=(Duration --s=10)

  done := monitor.Latch
  task::
    run-captive-portal-setup config --state=state --driver=driver --assets={:}
    done.set true

  // First portal round: fail STA connect after submitting valid code.
  port := driver.ports.receive
  expect-equals 403 (post-form port "ssid=Home&password=wrongpass&setup-code=000000")
  expect-equals 200 (post-form port "ssid=Home&password=wrongpass&setup-code=654321")

  // Second portal round: the notice banner explains the previous failure.
  port = driver.ports.receive
  page := get-body port "/"
  expect (page.contains "Could not connect to Home")
  expect-not (page.contains "wrongpass")
  expect-equals 200 (post-form port "ssid=Home&password=rightpass&setup-code=654321")

  done.get
  expect-structural-equals ["per-device-secret", "per-device-secret"] driver.established-passwords
  expect-structural-equals [["Home", "wrongpass"], ["Home", "rightpass"]] driver.connect-attempts
  expect-not platform.validation-pending
  expect-equals 1 platform.validations
  expect state.is-running
  expect state.has-wifi-configuration

test-timeout-when-already-configured:
  state := fake-state
  platform := fake-platform state
  state.mark-wifi-configured
  state.run-setup

  driver := FakeWifiDriver
  security := SetupSecurity.open
  config := SetupConfig --ssid="my-device" --security=security --timeout=(Duration --ms=50)

  run-captive-portal-setup config --state=state --driver=driver --assets={:}
  expect state.is-running
  expect-equals 2 platform.reboots  // Once in run-setup, once when timeout fires.

test-establish-failure-recovers:
  state := fake-state
  platform := fake-platform state
  state.run-setup

  driver := FakeWifiDriver
  driver.establish-throws = true
  config := SetupConfig --ssid="my-device" --security=SetupSecurity.open
  run-captive-portal-setup config --state=state --driver=driver --assets={:}
  expect state.is-running
  expect-equals 2 platform.reboots

test-pending-factory-reset-returns:
  state := fake-state
  platform := fake-platform state
  state.run-setup
  zygote-bucket := platform.open-bucket mode.ModeState.BUCKET-PATH
  zygote-bucket["reset-pending"] = {"buckets": {:}, "regions": [], "all-flash-regions": false}

  driver := FakeWifiDriver
  driver.establish-throws = true
  config := SetupConfig --ssid="my-device" --security=SetupSecurity.open
  run-captive-portal-setup config --state=state --driver=driver --assets={:}
  expect state.is-running
  expect-equals 0 driver.established-passwords.size
