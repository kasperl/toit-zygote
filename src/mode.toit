// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import esp32
import system.firmware
import system.storage
import system.containers

DEVELOPMENT/bool ::= containers.images.any: it.name == "jaguar"
RUNNING/bool ::= (ZYGOTE-STORE_.get ZYGOTE-STATE-KEY_) != ZYGOTE-STATE-SETUP_

run-application -> none:
  ZYGOTE-STORE_.remove ZYGOTE-STATE-KEY_
  esp32.deep-sleep (Duration --ms=10)

run-setup -> none:
  // Never persist the "setup" state from an unvalidated OTA image:
  // roll back to the previous firmware slot instead so it does not wake
  // up stuck in setup mode. Use `firmware.rollback` (with `esp32.reset`
  // fallback) rather than `esp32.deep-sleep`, because Toit builds ESP32
  // bootloaders with `CONFIG_BOOTLOADER_SKIP_VALIDATE_IN_DEEP_SLEEP`,
  // which fast-boots from RTC memory and skips OTA rollback.
  if firmware.is-validation-pending:
    catch --trace: firmware.rollback
    esp32.reset
  else:
    ZYGOTE-STORE_[ZYGOTE-STATE-KEY_] = ZYGOTE-STATE-SETUP_
    esp32.deep-sleep (Duration --ms=10)

has-wifi-configuration -> bool:
  if has-firmware-wifi-configuration_: return true
  // An image booting with `is-validation-pending` was just installed
  // over the network via OTA; always let the application try `net.open`
  // with the SDK's saved NVS credentials even if the previous firmware
  // predated the zygote `wifi-configured` flag.
  if firmware.is-validation-pending: return true
  return ZYGOTE-STORE_.get ZYGOTE-WIFI-CONFIGURED-KEY_ --if-absent=(: false)

mark-wifi-configured -> none:
  ZYGOTE-STORE_[ZYGOTE-WIFI-CONFIGURED-KEY_] = true

clear-wifi-configured -> none:
  if not firmware.is-validation-pending:
    ZYGOTE-STORE_.remove ZYGOTE-WIFI-CONFIGURED-KEY_

is-missing-wifi-configuration-error exception/any -> bool:
  return "$exception".contains "wifi ssid not provided"

has-firmware-wifi-configuration_ -> bool:
  return (extract-firmware-wifi-ssid firmware.config) != null

/**
Extracts the embedded WiFi SSID from $config, or null if none is present.

Toit's WiFi service reads `config["wifi"]["wifi.ssid"]` (populated by
  `jag flash` and `toit tool firmware --config`), while custom configs may
  set top-level `config["wifi.ssid"]`. Checks both.
*/
extract-firmware-wifi-ssid config/firmware.FirmwareConfig -> string?:
  wifi-config := config[WIFI-CONFIG-KEY_]
  if wifi-config is Map:
    ssid := wifi-config.get WIFI-SSID-KEY_
    if ssid is string and ssid != "": return ssid
  ssid := config[WIFI-SSID-KEY_]
  return (ssid is string and ssid != "") ? ssid : null

ZYGOTE-STORE_               ::= storage.Bucket.open --flash "github.com/kasperl/toit-zygote"
ZYGOTE-STATE-KEY_           ::= "state"
ZYGOTE-STATE-SETUP_         ::= "setup"
ZYGOTE-WIFI-CONFIGURED-KEY_ ::= "wifi-configured"
WIFI-CONFIG-KEY_            ::= "wifi"
WIFI-SSID-KEY_              ::= "wifi.ssid"
