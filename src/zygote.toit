// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

/**
Zygote: a two-container setup that lets a Toit application fall back to a
  captive-portal WiFi provisioning mode.

Import this library to get the whole public API. The mode helpers are
  also available as `import zygote.mode as mode`.
*/

import .app
import .config
import .credentials
import .device-secret
import .portal show Portal SetupCodeGuard
import .setup
import .store

export *
