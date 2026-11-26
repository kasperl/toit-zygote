// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import expect show *
import net

import zygote show *
import zygote.mode as mode

import .fake-platform

config-with reentry/Reentry -> SetupConfig:
  security := SetupSecurity --ap=ApSecurity.open --auth=PortalAuth.none --reentry=reentry
  return SetupConfig --ssid="test" --security=security --retry-period=(Duration --ms=1)

main:
  test-not-running
  test-unconfigured
  test-missing-wifi-error
  test-exact-retry-count
  test-retries-reset-after-success
  test-min-outage
  test-manual-and-never-reentry
  test-unexpected-failure-reboots
  test-pending-factory-reset-completes

test-not-running:
  state := fake-state
  state.run-setup
  platform := fake-platform state
  reboots := platform.reboots
  opens := 0
  run-application-loop (config-with Reentry.automatic)
      --state=state
      --open=(:: opens++; throw "should not open"):
    throw "should not run"
  expect-equals 0 opens
  expect-equals reboots platform.reboots

test-unconfigured:
  state := fake-state
  platform := fake-platform state
  opens := 0
  run-application-loop (config-with Reentry.automatic)
      --state=state
      --open=(:: opens++; throw "should not open"):
    throw "should not run"
  expect-equals 0 opens
  expect-not state.is-running
  expect-equals 1 platform.reboots

test-missing-wifi-error:
  state := fake-state
  platform := fake-platform state
  state.mark-wifi-configured
  opens := 0
  run-application-loop (config-with Reentry.manual)
      --state=state
      --open=(:: opens++; throw "WIFI_CONNECT_FAILED: wifi ssid not provided"):
    throw "should not run"
  expect-equals 1 opens
  expect-not state.has-wifi-configuration
  expect-not state.is-running
  expect-equals 1 platform.reboots

test-exact-retry-count:
  state := fake-state
  platform := fake-platform state
  state.mark-wifi-configured
  opens := 0
  run-application-loop (config-with (Reentry.automatic --after-failures=3))
      --state=state
      --open=(:: opens++; throw "auth_fail"):
    throw "should not run"
  expect-equals 3 opens
  expect-not state.is-running
  expect-equals 1 platform.reboots

test-retries-reset-after-success:
  state := fake-state
  platform := fake-platform state
  platform.validation-pending = true
  state.mark-wifi-configured

  // Two failures, a successful connection whose app throws once, two more
  // failures, then a clean connection that exits. Because the success
  // reset the counter, 3 failures in a row are never reached.
  step := 0
  ran := 0
  run-application-loop (config-with (Reentry.automatic --after-failures=3))
      --state=state
      --open=(::
        step++
        if step == 1 or step == 2 or step == 4 or step == 5: throw "transient"
        net.open):
    | network/net.Interface |
    ran++
    if ran == 1: throw "app error"

  expect-equals 6 step
  expect-equals 2 ran
  expect state.is-running
  expect-equals 0 platform.reboots
  // Pending firmware was validated on the first connection.
  expect-equals 1 platform.validations
  expect-not platform.validation-pending

test-min-outage:
  state := fake-state
  platform := fake-platform state
  state.mark-wifi-configured

  now-us := 1_000_000
  opens := 0
  run-application-loop (config-with (Reentry.automatic --after-failures=3 --min-outage=(Duration --s=60)))
      --state=state
      --now=(:: now-us)
      --open=(::
        opens++
        if opens == 4: now-us += 60_000_000
        throw "still failing"):
    throw "should not run"

  // Failure 3 happened at 0s (< 60s), so setup waited until failure 4 at 60s.
  expect-equals 4 opens
  expect-not state.is-running
  expect-equals 1 platform.reboots

test-manual-and-never-reentry:
  [Reentry.manual, Reentry.never].do: | reentry/Reentry |
    state := fake-state
    platform := fake-platform state
    state.mark-wifi-configured
    opens := 0
    ran := false
    run-application-loop (config-with reentry)
        --state=state
        --open=(::
          opens++
          if opens <= 6: throw "no wifi"
          net.open):
      ran = true
    expect ran
    expect-equals 7 opens
    expect state.is-running
    expect-equals 0 platform.reboots

test-unexpected-failure-reboots:
  state := fake-state
  platform := fake-platform state
  platform.validation-check-throws = true
  run-application-loop (config-with Reentry.automatic)
      --state=state
      --open=(:: net.open):
    throw "should not run"
  expect-equals 1 platform.reboots

test-pending-factory-reset-completes:
  state := fake-state
  platform := fake-platform state
  store := ConfigStore.open "com.example.app" --state=state
  store["k"] = "v"
  zygote-bucket := platform.open-bucket mode.ModeState.BUCKET-PATH
  zygote-bucket["reset-pending"] = {"buckets": {:}, "regions": [], "all-flash-regions": false}

  // After the factory reset completes, the device has no WiFi configuration
  // and immediately reboots into setup mode.
  run-application-loop (config-with Reentry.automatic)
      --state=state
      --open=(:: throw "should not open"):
    throw "should not run"
  expect-null (store.get "k")
  expect-not state.is-running
  expect-equals 1 platform.reboots
