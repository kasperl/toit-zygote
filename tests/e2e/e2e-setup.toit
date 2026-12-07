// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import encoding.hex
import esp32
import system.firmware

import zygote show run-captive-portal-setup
import zygote.mode as mode

import .config

main:
  mac := hex.encode esp32.mac-address
  print "[E2E] BOOT container=setup running=$mode.RUNNING validation-pending=$firmware.is-validation-pending mac=$mac ssid=$e2e-ssid level=$e2e-level"
  run-captive-portal-setup e2e-config
