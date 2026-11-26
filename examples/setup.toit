// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import zygote show run-captive-portal-setup

import .config

main:
  run-captive-portal-setup CONFIG
