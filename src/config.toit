// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

/**
Configuration of the zygote setup and application containers.

The security of the WiFi provisioning is configured through three
  independent choices, combined in a $SetupSecurity:

- $ApSecurity: who can join the setup access point and who can read the
  traffic on it.
- $PortalAuth: who may submit credentials through the captive portal.
- $Reentry: when a device that was configured before reopens the setup.

See the README section "Choosing a security level" for the consequences
  of each choice.
*/

import log

import .credentials

/**
The security of the setup access point.

- $ApSecurity.open: no WiFi password. Anyone in range can join and
  passively read everything typed into the portal, including the home
  WiFi password.
- $ApSecurity.shared: WPA2 with the same passphrase on all devices.
  Anyone who knows the passphrase can join and decrypt captured traffic.
- $ApSecurity.per-device: WPA2 with a passphrase unique to each device,
  typically printed on a label.
*/
class ApSecurity:
  static KIND-OPEN_       ::= 0
  static KIND-SHARED_     ::= 1
  static KIND-PER-DEVICE_ ::= 2

  kind_/int
  password_/string?
  provider_/Lambda?

  /** Constructs an open (unencrypted) access point configuration. */
  constructor.open:
    kind_ = KIND-OPEN_
    password_ = null
    provider_ = null

  /**
  Constructs a WPA2 configuration with a $password shared by all devices.

  The $password must be 8 to 63 bytes long.
  */
  constructor.shared --password/string:
    check-password_ password
    kind_ = KIND-SHARED_
    password_ = password
    provider_ = null

  /**
  Constructs a WPA2 configuration with a passphrase unique to each device.

  The $password-provider is called without arguments when the setup
    starts and must return a passphrase of 8 to 63 bytes. See
    `derive-device-password` and `read-provisioned-secret`.
  */
  constructor.per-device --password-provider/Lambda:
    kind_ = KIND-PER-DEVICE_
    password_ = null
    provider_ = password-provider

  /** Whether the access point is open (unencrypted). */
  is-open -> bool:
    return kind_ == KIND-OPEN_

  /** Whether each device has its own passphrase. */
  is-per-device -> bool:
    return kind_ == KIND-PER-DEVICE_

  /**
  Returns the WPA2 passphrase, or the empty string for an open access
    point.

  Throws if a per-device provider returns an invalid passphrase.
  */
  password -> string:
    if kind_ == KIND-OPEN_: return ""
    if kind_ == KIND-SHARED_: return password_
    result := provider_.call
    if result is not string: throw "INVALID_ARGUMENT: password provider must return a string"
    check-password_ result
    return result

  static check-password_ password/string -> none:
    if not 8 <= password.size <= 63:
      throw "INVALID_ARGUMENT: access point password must be 8 to 63 bytes"

  stringify -> string:
    if kind_ == KIND-OPEN_: return "open"
    if kind_ == KIND-SHARED_: return "shared"
    return "per-device"

/**
The authorization required to submit credentials through the portal.

- $PortalAuth.none: anyone who reaches the portal can submit credentials.
- $PortalAuth.setup-code: the form requires a setup code. The code is
  compared in constant time. After too many wrong attempts the portal
  refuses further attempts until the device reboots.
*/
class PortalAuth:
  /** The default number of wrong setup-code attempts before lockout. */
  static DEFAULT-MAX-ATTEMPTS ::= 5

  provider_/Lambda?

  /**
  The number of wrong setup-code attempts after which the portal locks.

  The counter is kept in RAM and starts at zero on every boot.
  */
  max-attempts/int

  /** Constructs a configuration that does not require a setup code. */
  constructor.none:
    provider_ = null
    max-attempts = 0

  /**
  Constructs a configuration that requires a setup code.

  The $code-provider is called without arguments when the setup starts
    and must return a non-empty string. See `derive-device-setup-code` and
    `read-provisioned-secret`.

  The $max-attempts limits wrong attempts per boot. The counter is reset
    by a reboot, which includes the reboot at the end of every setup window
    on configured devices. A persistent counter would wear the flash and
    would let anyone lock out the owner permanently.
  */
  constructor.setup-code --code-provider/Lambda --.max-attempts=DEFAULT-MAX-ATTEMPTS:
    if max-attempts < 1: throw "INVALID_ARGUMENT: max-attempts must be positive"
    provider_ = code-provider

  /** Whether a setup code is required. */
  requires-code -> bool:
    return provider_ != null

  /** Returns the setup code, or null if none is required. */
  code -> string?:
    if not provider_: return null
    result := provider_.call
    if result is not string or result == "":
      throw "INVALID_ARGUMENT: setup code provider must return a non-empty string"
    return result

  stringify -> string:
    return requires-code ? "setup-code" : "none"

/**
When a device that was configured before reopens the setup.

A device that has never been configured always opens the setup; this
  policy does not apply to it. The setup also opens if the saved WiFi
  credentials disappear, because the device could not connect otherwise.

- $Reentry.automatic: reopen after repeated connection failures.
  Someone who can block the WiFi long enough (for example by jamming)
  can force the device into setup mode.
- $Reentry.manual: reopen only when the application calls
  `mode.run-setup`, for example on a button press.
- $Reentry.never: never reopen. Recovery requires `mode.factory-reset`.
*/
class Reentry:
  static KIND-AUTOMATIC_ ::= 0
  static KIND-MANUAL_    ::= 1
  static KIND-NEVER_     ::= 2

  kind_/int

  /** The number of consecutive failed connection attempts before setup. */
  after-failures/int

  /** The minimum time between the first failure and entering setup. */
  min-outage/Duration

  /**
  Constructs a policy that reopens the setup after $after-failures
    consecutive failed connection attempts, but no earlier than
    $min-outage after the first of them.
  */
  constructor.automatic --.after-failures=5 --.min-outage=Duration.ZERO:
    if after-failures < 1: throw "INVALID_ARGUMENT: after-failures must be positive"
    kind_ = KIND-AUTOMATIC_

  /** Constructs a policy that only reopens the setup on request. */
  constructor.manual:
    kind_ = KIND-MANUAL_
    after-failures = 0
    min-outage = Duration.ZERO

  /** Constructs a policy that never reopens the setup. */
  constructor.never:
    kind_ = KIND-NEVER_
    after-failures = 0
    min-outage = Duration.ZERO

  /** Whether the setup reopens automatically after failures. */
  is-automatic -> bool:
    return kind_ == KIND-AUTOMATIC_

  /** Whether the setup only reopens on request. */
  is-manual -> bool:
    return kind_ == KIND-MANUAL_

  /** Whether the setup never reopens. */
  is-never -> bool:
    return kind_ == KIND-NEVER_

  stringify -> string:
    if is-automatic: return "automatic($after-failures, $min-outage)"
    return is-manual ? "manual" : "never"

/**
A complete security configuration.

Use one of the presets or combine the three settings freely:

```
// Hobby device: open, anyone can configure it.
SetupSecurity.open

// Consumer device with a label: per-device WPA2 passphrase.
SetupSecurity.standard --password-provider=(:: derive-device-password --key=KEY)

// Sensitive device: per-device passphrase, setup code, manual re-entry.
SetupSecurity.strict
    --password-provider=(:: derive-device-password --key=KEY)
    --code-provider=(:: derive-device-setup-code --key=KEY)

// Custom: open access point, but a setup code shown on a display.
SetupSecurity
    --ap=ApSecurity.open
    --auth=(PortalAuth.setup-code --code-provider=(:: display-code))
    --reentry=Reentry.manual
```
*/
class SetupSecurity:
  ap/ApSecurity
  auth/PortalAuth
  reentry/Reentry

  /** Constructs a custom combination. */
  constructor --.ap --.auth --.reentry:

  /**
  The OPEN preset: open access point, no setup code, automatic re-entry.

  Anyone in range can read the submitted WiFi password and can
    reconfigure the device while it is in setup mode. Only use this for
    devices where that is acceptable.
  */
  constructor.open:
    ap = ApSecurity.open
    auth = PortalAuth.none
    reentry = Reentry.automatic

  /**
  The STANDARD preset: per-device WPA2 passphrase, no setup code,
    automatic re-entry after 5 failures spanning at least 10 minutes.
  */
  constructor.standard --password-provider/Lambda:
    ap = ApSecurity.per-device --password-provider=password-provider
    auth = PortalAuth.none
    reentry = Reentry.automatic --after-failures=5 --min-outage=(Duration --m=10)

  /**
  The STRICT preset: per-device WPA2 passphrase, setup code, and manual
    re-entry.
  */
  constructor.strict --password-provider/Lambda --code-provider/Lambda:
    ap = ApSecurity.per-device --password-provider=password-provider
    auth = PortalAuth.setup-code --code-provider=code-provider
    reentry = Reentry.manual

  stringify -> string:
    return "ap=$ap, auth=$auth, reentry=$reentry"

/**
The configuration shared by the application and the setup container.

Define it once in a library imported by both containers, so they agree.
*/
class SetupConfig:
  /** The default WiFi channels scanned for access points. */
  static DEFAULT-CHANNELS ::= #[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]

  /** The SSID of the setup access point. */
  ssid/string

  /** The security configuration. */
  security/SetupSecurity

  /** How long a configured device stays in setup mode before retrying. */
  timeout/Duration

  /** The value of $timeout used when Jaguar is installed. */
  development-timeout/Duration

  /** The WiFi channels scanned for access points. */
  channels/ByteArray

  /** The delay between connection attempts in the application. */
  retry-period/Duration

  /**
  The logger for the portal's HTTP server.

  Defaults to a logger without debug messages, because the HTTP server
    logs request paths at debug level.
  */
  http-logger/log.Logger

  /**
  Constructs a configuration.

  The $security argument is required: choosing a security level is a
    deliberate decision. See $SetupSecurity.
  */
  constructor
      --.ssid
      --.security
      --.timeout=(Duration --m=3)
      --.development-timeout=(Duration --s=30)
      --.channels=DEFAULT-CHANNELS
      --.retry-period=(Duration --m=1)
      --http-logger/log.Logger?=null:
    error := Credentials.validate-ssid ssid
    if error: throw "INVALID_ARGUMENT: $error"
    if channels.is-empty: throw "INVALID_ARGUMENT: channels must not be empty"
    channels.do: if not 1 <= it <= 14: throw "INVALID_ARGUMENT: invalid channel $it"
    this.http-logger = http-logger or
        ((log.default.with-name "zygote.http").with-level log.INFO-LEVEL)
