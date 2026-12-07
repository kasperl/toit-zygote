// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

/**
The application side of the zygote: connects to the network, runs the
  application, and hands control to the setup container when the
  $Reentry policy says so.

```
import zygote show *
import .config  // Defines CONFIG, shared with the setup container.

main:
  run-application-loop CONFIG: | network/net.Interface |
    // Your application. It may throw; the loop handles reconnecting.
```
*/

import log
import net

import .config
import .mode as mode

app-logger_ ::= log.default.with-name "zygote.app"

/**
Runs the application with a network connection.

Returns immediately if the device is in setup mode, so the application
  container can always be installed and started.

Opens the network and calls the $block with it. When the $block throws,
  the network is closed and reopened after $SetupConfig.retry-period. When
  the $block returns normally, this function returns.

After the first successful connection, pending firmware is validated, so
  firmware installed over the network does not roll back.

Enters the setup mode:
- if the device has never been configured,
- if the saved WiFi credentials disappeared,
- if the $Reentry policy is automatic and connecting failed often enough.

The $open lambda opens the network and $now returns the monotonic time in
  microseconds; tests replace them.
*/
run-application-loop config/SetupConfig -> none
    --state/mode.ModeState=mode.default-state
    --open/Lambda=(:: net.open)
    --now/Lambda=(:: Time.monotonic-us)
    [block]:
  state.complete-pending-factory-reset
  if not state.is-running: return

  exception := catch --trace:
    run-loop_ config state open now block
    return
  // Something unexpected failed outside the application block, for example
  // while accessing flash. Reboot rather than leaving the device idle.
  app-logger_.error "application loop failed; rebooting" --tags={"error": "$exception"}
  sleep config.retry-period
  state.platform.reboot

run-loop_ config/SetupConfig state/mode.ModeState open/Lambda now/Lambda [block] -> none:
  // We rely on the recorded flag rather than waiting for `net.open` to
  // throw, because the WiFi service can hang when no credentials exist.
  if not state.has-wifi-configuration:
    app-logger_.info "wifi has never been configured; entering setup mode"
    state.run-setup
    return

  reentry := config.security.reentry
  failures := 0
  first-failure-us/int? := null
  while true:
    network/net.Interface? := null
    connected := false
    exception := catch --trace:
      network = open.call
      connected = true
      failures = 0
      first-failure-us = null
      state.on-connected
      block.call network
    if network: catch --trace: network.close
    if not exception: return

    if not connected:
      if mode.is-missing-wifi-configuration-error exception:
        app-logger_.info "wifi is not configured; entering setup mode"
        state.clear-wifi-configured
        state.run-setup
        return
      failures++
      current-us := now.call
      if not first-failure-us: first-failure-us = current-us
      outage := Duration --us=(current-us - first-failure-us)
      app-logger_.warn "connecting failed" --tags={"failures": failures}
      if reentry.is-automatic and failures >= reentry.after-failures and outage >= reentry.min-outage:
        // We keep failing to connect. We assume that this is because the
        // WiFi credentials are wrong, so we enter the setup mode.
        app-logger_.info "entering setup mode after repeated failures"
        state.run-setup
        return
    sleep config.retry-period
