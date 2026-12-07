// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import zygote show *

// For production devices, prefer SetupSecurity.standard or
// SetupSecurity.strict with a per-device secret instead of .open.
// See the README section "Choosing a security level".
CONFIG ::= SetupConfig
    --ssid="my-device"
    --security=SetupSecurity.open
    --timeout=(Duration --m=3)
    --development-timeout=(Duration --s=30)
    --retry-period=(Duration --m=1)
