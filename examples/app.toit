// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import log
import net
import ntp

import zygote show ConfigStore run-application-loop
import zygote.mode as mode

import .config

PERIOD ::= mode.DEVELOPMENT ? (Duration --s=10) : (Duration --m=1)

main:
  run-application-loop CONFIG: | network/net.Interface |
    run network

run network/net.Interface:
  tags/Map? := mode.DEVELOPMENT ? {"mode": "development"} : null
  store := ConfigStore.open "com.example.zygote-demo"
  try:
    boots := (store.get "boots" --if-absent=: 0) + 1
    store["boots"] = boots
    log.info "started" --tags={"boots": boots}

    while true:
      log.info "running" --tags=tags
      result := ntp.synchronize --network=network
      if result:
        log.info "contacted ntp server" --tags={
          "adjustment": result.adjustment,
          "accuracy": result.accuracy,
        }
      sleep PERIOD
  finally:
    store.close
