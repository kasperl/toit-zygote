// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import system.storage

import zygote.mode as mode

counter_ := 0

/**
A $mode.Platform for tests.

Uses RAM buckets with a unique prefix, so tests do not interfere. The
  $reboot method records the reboot and returns, unlike on a device.
*/
class FakePlatform implements mode.Platform:
  prefix_/string
  validation-pending/bool := false
  validate-result/bool := true
  validations/int := 0
  reboots/int := 0
  rollbacks/int := 0
  firmware-ssid/string? := null
  wifi-resets/int := 0
  wifi-reset-throws/bool := false
  validation-check-throws/bool := false
  regions/List := []
  deleted-regions/List := []

  constructor:
    prefix_ = "test-$(counter_++)-$(random)"

  is-validation-pending -> bool:
    if validation-check-throws: throw "FLASH_ERROR"
    return validation-pending

  validate-firmware -> bool:
    validations++
    if validate-result: validation-pending = false
    return validate-result

  reboot -> none:
    reboots++

  rollback -> none:
    rollbacks++

  firmware-wifi-ssid -> string?:
    return firmware-ssid

  reset-wifi -> none:
    wifi-resets++
    if wifi-reset-throws: throw "WiFi unavailable"

  open-bucket path/string -> storage.Bucket:
    return storage.Bucket.open --ram "$prefix_/$path"

  list-flash-regions -> List:
    return regions.copy

  delete-flash-region path/string -> none:
    deleted-regions.add path
    regions.remove path

/** Creates a fresh mode state backed by a new $FakePlatform. */
fake-state -> mode.ModeState:
  return mode.ModeState --platform=FakePlatform

/** Returns the $FakePlatform of the given $state. */
fake-platform state/mode.ModeState -> FakePlatform:
  return state.platform as FakePlatform
