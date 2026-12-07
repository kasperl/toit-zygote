// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import encoding.hex
import encoding.json
import esp32
import http
import net
import system.firmware

import zygote show ConfigStore run-application-loop
import zygote.mode as mode

import .config

main:
  mac := hex.encode esp32.mac-address
  print "[E2E] BOOT container=app running=$mode.RUNNING validation-pending=$firmware.is-validation-pending mac=$mac level=$e2e-level"
  run-application-loop e2e-config: | network/net.Interface |
    serve-control network mac

serve-control network/net.Interface mac/string:
  store := ConfigStore.open "com.example.zygote-e2e"
  boots := (store.get "boots" --if-absent=: 0) + 1
  store["boots"] = boots
  store["marker"] = "configured"
  store.close

  print "[E2E] CONNECTED ip=$network.address boots=$boots validation-pending=$firmware.is-validation-pending"

  action/string? := null
  socket := network.tcp-listen 8080
  server := http.Server --max-tasks=2
  try:
    catch --unwind=(: not action):
      server.listen socket:: | request/http.Request writer/http.ResponseWriter |
        while request.body.read: null
        writer.headers.set "Connection" "close"
        if request.path == "/status":
          s := ConfigStore.open "com.example.zygote-e2e"
          payload := {
            "boots": s.get "boots",
            "marker": s.get "marker",
            "validation-pending": firmware.is-validation-pending,
            "development": mode.DEVELOPMENT,
            "mac": mac,
            "level": e2e-level,
          }
          s.close
          writer.headers.set "Content-Type" "application/json"
          writer.out.write (json.encode payload)
        else if request.method == "POST" and request.path == "/setup":
          writer.headers.set "Content-Type" "text/plain"
          writer.out.write "entering setup"
          action = "setup"
          socket.close
        else if request.method == "POST" and request.path == "/factory-reset":
          writer.headers.set "Content-Type" "text/plain"
          writer.out.write "resetting"
          action = "factory-reset"
          socket.close
        else:
          writer.write-headers http.STATUS-NOT-FOUND
          writer.out.write "not found"
  finally:
    catch: socket.close

  sleep --ms=200
  if action == "setup":
    print "[E2E] ACTION=setup"
    mode.run-setup
  else if action == "factory-reset":
    print "[E2E] ACTION=factory-reset"
    mode.factory-reset
