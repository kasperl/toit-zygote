// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import encoding.hex
import esp32
import system.firmware

import zygote show *

// Test-only key for hardware E2E verification. Do not reuse in production.
E2E-TEST-KEY ::= "zygote-e2e-test-key-0123456789ab".to-byte-array

e2e-level -> string:
  level := firmware.config["e2e.level"]
  return level is string ? level : "strict"

e2e-ssid -> string:
  mac := hex.encode esp32.mac-address
  return "zygote-e2e-$(mac[mac.size - 4..])"

e2e-config -> SetupConfig:
  level := e2e-level
  security/SetupSecurity := ?
  if level == "open":
    security = SetupSecurity.open
  else if level == "standard":
    security = SetupSecurity.standard
        --password-provider=(:: derive-device-password --key=E2E-TEST-KEY)
  else if level == "strict":
    security = SetupSecurity.strict
        --password-provider=(:: derive-device-password --key=E2E-TEST-KEY)
        --code-provider=(:: derive-device-setup-code --key=E2E-TEST-KEY)
  else:
    throw "unknown e2e.level: $level"

  return SetupConfig
      --ssid=e2e-ssid
      --security=security
      --timeout=(Duration --s=45)
      --development-timeout=(Duration --s=20)
      --retry-period=(Duration --s=5)
