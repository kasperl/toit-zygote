// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import expect show *
import system.firmware

import zygote.mode as mode

import .fake-platform

class FakeFirmwareConfig implements firmware.FirmwareConfig:
  entries_/Map
  constructor .entries_:
  operator [] key/string -> any:
    return entries_.get key
  ubjson -> ByteArray:
    return #[]

main:
  test-running-and-setup
  test-setup-not-persisted-while-validation-pending
  test-wifi-configuration
  test-extract-firmware-wifi-ssid
  test-validation
  test-missing-wifi-error

test-running-and-setup:
  state := fake-state
  platform := fake-platform state
  expect state.is-running

  state.run-setup
  expect-not state.is-running
  expect-equals 1 platform.reboots

  // A new state on the same storage sees the persisted request.
  other := mode.ModeState --platform=platform
  expect-not other.is-running

  state.run-application
  expect state.is-running
  expect-equals 2 platform.reboots

test-setup-not-persisted-while-validation-pending:
  state := fake-state
  platform := fake-platform state
  platform.validation-pending = true
  state.run-setup
  expect state.is-running
  expect-equals 0 platform.reboots
  expect-equals 1 platform.rollbacks

test-wifi-configuration:
  state := fake-state
  platform := fake-platform state
  expect-not state.has-wifi-configuration

  state.mark-wifi-configured
  expect state.has-wifi-configuration
  // Marking twice is harmless.
  state.mark-wifi-configured
  expect state.has-wifi-configuration

  state.clear-wifi-configured
  expect-not state.has-wifi-configuration

  platform.firmware-ssid = ""
  expect-not state.has-wifi-configuration
  platform.firmware-ssid = "baked-in"
  expect state.has-wifi-configuration
  expect state.has-firmware-wifi-configuration
  platform.firmware-ssid = null

  // Freshly installed firmware is allowed to try the saved credentials.
  platform.validation-pending = true
  expect state.has-wifi-configuration

  // Clearing is ignored while validation is pending.
  platform.validation-pending = false
  state.mark-wifi-configured
  platform.validation-pending = true
  state.clear-wifi-configured
  platform.validation-pending = false
  expect state.has-wifi-configuration

test-extract-firmware-wifi-ssid:
  expect-null (mode.extract-firmware-wifi-ssid (FakeFirmwareConfig {:}))
  expect-equals "nested" (mode.extract-firmware-wifi-ssid (FakeFirmwareConfig {
    "wifi": {"wifi.ssid": "nested", "wifi.password": "secret"},
  }))
  expect-equals "flat" (mode.extract-firmware-wifi-ssid (FakeFirmwareConfig {
    "wifi.ssid": "flat",
  }))
  expect-equals "nested" (mode.extract-firmware-wifi-ssid (FakeFirmwareConfig {
    "wifi": {"wifi.ssid": "nested"},
    "wifi.ssid": "flat",
  }))
  expect-equals "flat" (mode.extract-firmware-wifi-ssid (FakeFirmwareConfig {
    "wifi": {"wifi.ssid": ""},
    "wifi.ssid": "flat",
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

test-validation:
  state := fake-state
  platform := fake-platform state
  expect-not state.validate-firmware-if-pending
  expect-equals 0 platform.validations

  platform.validation-pending = true
  expect state.validate-firmware-if-pending
  expect-equals 1 platform.validations
  expect-not platform.validation-pending

  platform.validation-pending = true
  platform.validate-result = false
  expect-not state.validate-firmware-if-pending

  // Connecting marks the WiFi as configured and validates.
  state = fake-state
  platform = fake-platform state
  platform.validation-pending = true
  state.on-connected
  expect-equals 1 platform.validations
  platform.validation-pending = false
  expect state.has-wifi-configuration

test-missing-wifi-error:
  expect (mode.is-missing-wifi-configuration-error "WIFI_CONNECT_FAILED: wifi ssid not provided")
  expect-not (mode.is-missing-wifi-configuration-error "WIFI_CONNECT_FAILED: auth_fail")
  expect-not (mode.is-missing-wifi-configuration-error null)
