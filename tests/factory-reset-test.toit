// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import expect show *

import zygote show ConfigStore
import zygote.mode as mode

import .fake-platform

main:
  test-config-store
  test-factory-reset
  test-reset-without-reboot-and-failing-wifi
  test-all-flash-regions
  test-interrupted-reset
  test-invalid-arguments

test-config-store:
  state := fake-state
  store := ConfigStore.open "com.example.app" --state=state
  store["a"] = 1
  store["b"] = "two"
  store["a"] = 3
  expect-equals 3 store["a"]
  expect-equals ["a", "b"] store.keys.sort
  store.remove "b"
  expect-null (store.get "b")
  expect-equals 42 (store.get "b" --if-absent=: 42)
  expect-equals ["a"] store.keys

  // Reopening sees the recorded keys.
  reopened := ConfigStore.open "com.example.app" --state=state
  expect-equals ["a"] reopened.keys
  expect-equals 3 reopened["a"]

  expect-throw "INVALID_ARGUMENT: reserved key": store[mode.STORE-INDEX-KEY] = 1
  expect-throw "INVALID_ARGUMENT: reserved bucket path":
    ConfigStore.open mode.ModeState.BUCKET-PATH --state=state

test-factory-reset:
  state := fake-state
  platform := fake-platform state

  store1 := ConfigStore.open "com.example.app" --state=state
  store1["token"] = "secret"
  store1["calibration"] = [1, 2, 3]
  store2 := ConfigStore.open "com.example.other" --state=state
  store2["x"] = true

  explicit := platform.open-bucket "legacy-bucket"
  explicit["api-key"] = "k"
  explicit["keep-me"] = "unlisted keys survive"

  platform.regions = ["log-region", "other-region"]
  state.mark-wifi-configured
  state.run-setup
  expect-not state.is-running
  reboots-before := platform.reboots

  state.factory-reset
      --buckets={"legacy-bucket": ["api-key", "missing-key"]}
      --regions=["log-region"]

  expect-equals reboots-before + 1 platform.reboots
  expect-equals 1 platform.wifi-resets
  expect-equals ["log-region"] platform.deleted-regions

  expect-null (store1.get "token")
  expect-null (store1.get "calibration")
  expect-null (store2.get "x")
  expect-equals [] (ConfigStore.open "com.example.app" --state=state).keys
  expect-null (explicit.get "api-key")
  expect-equals "unlisted keys survive" (explicit.get "keep-me")

  expect state.is-running
  expect-not state.has-wifi-configuration
  expect-not state.complete-pending-factory-reset

test-reset-without-reboot-and-failing-wifi:
  state := fake-state
  platform := fake-platform state
  platform.wifi-reset-throws = true
  store := ConfigStore.open "com.example.app" --state=state
  store["k"] = "v"
  state.factory-reset --no-reboot
  expect-equals 0 platform.reboots
  expect-equals 1 platform.wifi-resets
  expect-null (store.get "k")

test-all-flash-regions:
  state := fake-state
  platform := fake-platform state
  platform.regions = ["a", "b", "c"]
  state.factory-reset --all-flash-regions --no-reboot
  expect-equals ["a", "b", "c"] platform.deleted-regions

test-interrupted-reset:
  state := fake-state
  platform := fake-platform state
  store := ConfigStore.open "com.example.app" --state=state
  store["k"] = "v"
  state.mark-wifi-configured

  // Simulate a power loss right after the plan was persisted.
  zygote-bucket := platform.open-bucket mode.ModeState.BUCKET-PATH
  zygote-bucket["reset-pending"] = {"buckets": {:}, "regions": ["r"], "all-flash-regions": false}

  // The next boot resumes the reset.
  resumed := mode.ModeState --platform=platform
  expect resumed.complete-pending-factory-reset
  expect-null (store.get "k")
  expect-equals ["r"] platform.deleted-regions
  expect-not resumed.has-wifi-configuration
  expect-not resumed.complete-pending-factory-reset

test-invalid-arguments:
  state := fake-state
  expect-throw "INVALID_ARGUMENT: bucket keys must be a list of strings":
    state.factory-reset --buckets={"b": "not-a-list"} --no-reboot
  expect-throw "INVALID_ARGUMENT: bucket keys must be a list of strings":
    state.factory-reset --buckets={"b": [1]} --no-reboot
  expect-throw "INVALID_ARGUMENT: region paths must be strings":
    state.factory-reset --regions=[1] --no-reboot
  // Nothing was started.
  expect-not state.complete-pending-factory-reset
