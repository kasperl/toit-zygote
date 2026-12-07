// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import expect show *

import zygote show *

main:
  test-ap-security
  test-portal-auth
  test-reentry
  test-presets
  test-setup-config

test-ap-security:
  open := ApSecurity.open
  expect open.is-open
  expect-equals "" open.password

  shared := ApSecurity.shared --password="12345678"
  expect-not shared.is-open
  expect-equals "12345678" shared.password
  expect-throw "INVALID_ARGUMENT: access point password must be 8 to 63 bytes":
    ApSecurity.shared --password="short"
  expect-throw "INVALID_ARGUMENT: access point password must be 8 to 63 bytes":
    ApSecurity.shared --password=("x" * 64)

  calls := 0
  per-device := ApSecurity.per-device --password-provider=::
    calls++
    "device-secret"
  expect per-device.is-per-device
  expect-equals 0 calls  // Providers are called lazily.
  expect-equals "device-secret" per-device.password
  expect-equals 1 calls

  bad := ApSecurity.per-device --password-provider=:: "short"
  expect-throw "INVALID_ARGUMENT: access point password must be 8 to 63 bytes": bad.password
  not-string := ApSecurity.per-device --password-provider=:: 42
  expect-throw "INVALID_ARGUMENT: password provider must return a string": not-string.password

test-portal-auth:
  none := PortalAuth.none
  expect-not none.requires-code
  expect-null none.code

  auth := PortalAuth.setup-code --code-provider=:: "123456"
  expect auth.requires-code
  expect-equals "123456" auth.code
  expect-equals PortalAuth.DEFAULT-MAX-ATTEMPTS auth.max-attempts
  expect-equals 3 (PortalAuth.setup-code --code-provider=(:: "1") --max-attempts=3).max-attempts

  expect-throw "INVALID_ARGUMENT: max-attempts must be positive":
    PortalAuth.setup-code --code-provider=(:: "1") --max-attempts=0
  empty := PortalAuth.setup-code --code-provider=:: ""
  expect-throw "INVALID_ARGUMENT: setup code provider must return a non-empty string": empty.code

test-reentry:
  automatic := Reentry.automatic
  expect automatic.is-automatic
  expect-equals 5 automatic.after-failures
  expect-equals Duration.ZERO automatic.min-outage
  expect Reentry.manual.is-manual
  expect Reentry.never.is-never
  expect-throw "INVALID_ARGUMENT: after-failures must be positive":
    Reentry.automatic --after-failures=0

test-presets:
  open := SetupSecurity.open
  expect open.ap.is-open
  expect-not open.auth.requires-code
  expect open.reentry.is-automatic

  standard := SetupSecurity.standard --password-provider=:: "per-device-pw"
  expect standard.ap.is-per-device
  expect-not standard.auth.requires-code
  expect standard.reentry.is-automatic
  expect-equals (Duration --m=10) standard.reentry.min-outage

  strict := SetupSecurity.strict
      --password-provider=(:: "per-device-pw")
      --code-provider=(:: "123456")
  expect strict.ap.is-per-device
  expect strict.auth.requires-code
  expect strict.reentry.is-manual

  custom := SetupSecurity
      --ap=ApSecurity.open
      --auth=(PortalAuth.setup-code --code-provider=(:: "1"))
      --reentry=Reentry.never
  expect-equals "ap=open, auth=setup-code, reentry=never" "$custom"

test-setup-config:
  config := SetupConfig --ssid="my-device" --security=SetupSecurity.open
  expect-equals "my-device" config.ssid
  expect-equals (Duration --m=3) config.timeout
  expect-equals SetupConfig.DEFAULT-CHANNELS config.channels
  expect-equals 13 config.channels.size

  expect-throw "INVALID_ARGUMENT: Please enter a network name (SSID).":
    SetupConfig --ssid="" --security=SetupSecurity.open
  expect-throw "INVALID_ARGUMENT: The network name must be at most 32 bytes.":
    SetupConfig --ssid=("x" * 33) --security=SetupSecurity.open
  expect-throw "INVALID_ARGUMENT: invalid channel 15":
    SetupConfig --ssid="s" --security=SetupSecurity.open --channels=#[1, 15]
  expect-throw "INVALID_ARGUMENT: channels must not be empty":
    SetupConfig --ssid="s" --security=SetupSecurity.open --channels=#[]
