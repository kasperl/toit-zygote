// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

/**
Persistent state shared between the application and the setup container.

The application and the setup container never run at the same time. They
  communicate through a small flash bucket: the application requests the
  setup mode by calling $run-setup, and the setup container hands control
  back by calling $run-application. Both functions reboot the device.

The module-level functions operate on $default-state, which is backed by
  flash and the real device. Tests and advanced users can construct their
  own $ModeState with a different $Platform.
*/

import esp32
import log
import net.wifi
import system.containers
import system.firmware
import system.storage

/** Whether the device runs with Jaguar installed (development mode). */
DEVELOPMENT/bool ::= containers.images.any: it.name == "jaguar"

/** The mode state backed by flash and the real device. */
default-state/ModeState ::= ModeState

/**
Whether the application container should run.

This is false when the device rebooted into setup mode. The value is
  computed once per boot.
*/
RUNNING/bool ::= default-state.is-running

/** Reboots into application mode. See $ModeState.run-application. */
run-application -> none:
  default-state.run-application

/** Reboots into setup mode. See $ModeState.run-setup. */
run-setup -> none:
  default-state.run-setup

/** Whether WiFi credentials are available. See $ModeState.has-wifi-configuration. */
has-wifi-configuration -> bool:
  return default-state.has-wifi-configuration

/** Records that WiFi credentials are known to work. See $ModeState.mark-wifi-configured. */
mark-wifi-configured -> none:
  default-state.mark-wifi-configured

/** Forgets that WiFi credentials were configured. See $ModeState.clear-wifi-configured. */
clear-wifi-configured -> none:
  default-state.clear-wifi-configured

/** Validates the running firmware if needed. See $ModeState.validate-firmware-if-pending. */
validate-firmware-if-pending -> bool:
  return default-state.validate-firmware-if-pending

/** Performs a factory reset. See $ModeState.factory-reset. */
factory-reset -> none
    --buckets/Map={:}
    --regions/List=[]
    --all-flash-regions/bool=false
    --reboot/bool=true:
  default-state.factory-reset
      --buckets=buckets
      --regions=regions
      --all-flash-regions=all-flash-regions
      --reboot=reboot

/** Finishes an interrupted factory reset. See $ModeState.complete-pending-factory-reset. */
complete-pending-factory-reset -> bool:
  return default-state.complete-pending-factory-reset

/**
Whether the given $exception signals that no WiFi credentials exist.

The check matches the error text thrown by the SDK's WiFi service
  ("wifi ssid not provided", Toit SDK v2.0). It must be updated if the
  SDK changes the message.
*/
is-missing-wifi-configuration-error exception/any -> bool:
  return "$exception".contains "wifi ssid not provided"

/**
The device operations that the mode state depends on.

The default implementation is $DevicePlatform. Tests provide fakes.
*/
interface Platform:
  /** Whether the running firmware still needs to be validated. */
  is-validation-pending -> bool

  /** Validates the running firmware. Returns whether validation succeeded. */
  validate-firmware -> bool

  /** Reboots the device. Does not return on a real device. */
  reboot -> none

  /** Rolls back unvalidated firmware to the previous slot and reboots. */
  rollback -> none

  /** Returns the WiFi SSID embedded in the firmware, or null. */
  firmware-wifi-ssid -> string?

  /** Removes the WiFi credentials saved by `wifi.open --save`. */
  reset-wifi -> none

  /** Opens the bucket with the given $path. */
  open-bucket path/string -> storage.Bucket

  /** Lists the paths of all flash regions. */
  list-flash-regions -> List

  /** Deletes the flash region with the given $path. */
  delete-flash-region path/string -> none

/** The $Platform implementation for real devices. */
class DevicePlatform implements Platform:
  is-validation-pending -> bool:
    return firmware.is-validation-pending

  validate-firmware -> bool:
    return firmware.validate

  rollback -> none:
    catch --trace: firmware.rollback
    esp32.reset

  reboot -> none:
    // Waking from `esp32.deep-sleep` triggers ESP-IDF's deep-sleep fast boot
    // (`CONFIG_BOOTLOADER_SKIP_VALIDATE_IN_DEEP_SLEEP`), skipping OTA rollback.
    pending := false
    catch --trace: pending = is-validation-pending
    if pending:
      rollback
    else:
      esp32.deep-sleep (Duration --ms=10)

  firmware-wifi-ssid -> string?:
    return extract-firmware-wifi-ssid firmware.config

  reset-wifi -> none:
    wifi.configure --reset

  open-bucket path/string -> storage.Bucket:
    return storage.Bucket.open --flash path

  list-flash-regions -> List:
    return storage.Region.list --flash

  delete-flash-region path/string -> none:
    storage.Region.delete --flash path

/**
The persistent zygote state.

Keeps track of whether the device should run the application or the setup
  container, whether WiFi credentials have been configured, which
  `ConfigStore` buckets exist, and whether a factory reset is in progress.
*/
class ModeState:
  /** The path of the flash bucket that holds the zygote state. */
  static BUCKET-PATH ::= "github.com/kasperl/toit-zygote"

  static STATE-KEY_           ::= "state"
  static STATE-SETUP_         ::= "setup"
  static WIFI-CONFIGURED-KEY_ ::= "wifi-configured"
  static STORES-KEY_          ::= "stores"
  static RESET-PENDING-KEY_   ::= "reset-pending"

  bucket_/storage.Bucket
  platform_/Platform
  logger_/log.Logger

  /**
  Constructs a mode state.

  Uses the zygote flash bucket unless a $bucket is given, and the real
    device unless a $platform is given.
  */
  constructor
      --bucket/storage.Bucket?=null
      --platform/Platform=DevicePlatform
      --logger/log.Logger=(log.default.with-name "zygote"):
    platform_ = platform
    logger_ = logger
    bucket_ = bucket or (platform.open-bucket BUCKET-PATH)

  /** The platform this state operates on. */
  platform -> Platform:
    return platform_

  /** Whether the application container should run (as opposed to setup). */
  is-running -> bool:
    return (bucket_.get STATE-KEY_) != STATE-SETUP_

  /** Clears the setup request and reboots into application mode. */
  run-application -> none:
    bucket_.remove STATE-KEY_
    platform_.reboot

  /**
  Requests the setup mode and reboots.

  If the running firmware is pending validation, the request is not
    persisted. Rebooting unvalidated firmware rolls back to the previous
    firmware, which must not wake up stuck in setup mode. In practice this
    means that a freshly installed firmware that never manages to connect
    is rolled back instead of entering setup.
  */
  run-setup -> none:
    if platform_.is-validation-pending:
      platform_.rollback
      return
    bucket_[STATE-KEY_] = STATE-SETUP_
    platform_.reboot

  /**
  Whether WiFi credentials are available.

  Returns true if the firmware embeds WiFi credentials, if the firmware is
    pending validation (it was just installed over the network, so the
    saved credentials work), or if $mark-wifi-configured has been called.
  */
  has-wifi-configuration -> bool:
    if has-firmware-wifi-configuration: return true
    if platform_.is-validation-pending: return true
    return (bucket_.get WIFI-CONFIGURED-KEY_) == true

  /** Whether the firmware embeds WiFi credentials (`wifi.ssid`). */
  has-firmware-wifi-configuration -> bool:
    ssid := platform_.firmware-wifi-ssid
    return ssid != null and ssid != ""

  /**
  Records that WiFi credentials are known to work.

  Only writes to flash if the flag is not already set.
  */
  mark-wifi-configured -> none:
    if (bucket_.get WIFI-CONFIGURED-KEY_) == true: return
    bucket_[WIFI-CONFIGURED-KEY_] = true

  /**
  Forgets that WiFi credentials were configured.

  Does nothing while the firmware is pending validation.
  */
  clear-wifi-configured -> none:
    if platform_.is-validation-pending: return
    bucket_.remove WIFI-CONFIGURED-KEY_

  /**
  Validates the running firmware if it is pending validation.

  Firmware installed over the network rolls back on the next reboot unless
    it is validated. Call this once the firmware has proven that it works,
    for example after connecting to the network.

  Returns whether the firmware was validated by this call.
  */
  validate-firmware-if-pending -> bool:
    if not platform_.is-validation-pending: return false
    validated := platform_.validate-firmware
    if validated:
      logger_.info "firmware validated"
    else:
      logger_.error "firmware validation failed"
    return validated

  /**
  Records a successful network connection.

  Marks WiFi as configured and validates pending firmware.
  */
  on-connected -> none:
    mark-wifi-configured
    validate-firmware-if-pending

  /**
  Registers the bucket with the given $path as a `ConfigStore`.

  Registered buckets are erased by $factory-reset.
  */
  register-store path/string -> none:
    stores := bucket_.get STORES-KEY_ --if-absent=: []
    if stores.contains path: return
    bucket_[STORES-KEY_] = stores + [path]

  /** Opens the bucket with the given $path through the platform. */
  open-bucket path/string -> storage.Bucket:
    return platform_.open-bucket path

  /**
  Performs a factory reset.

  Erases:
  - all `ConfigStore` buckets,
  - the given keys of the given $buckets, a map from bucket path to a list
    of keys, for example `{"my-app": ["token", "calibration"]}`,
  - the flash regions listed in $regions, or all flash regions if
    $all-flash-regions is true,
  - the WiFi credentials saved by the setup container,
  - the zygote state itself.

  WiFi credentials embedded in the firmware image cannot be erased. A device
    built with such credentials keeps using them after the reset.

  The reset is crash safe. Its plan is persisted first, and an interrupted
    reset is finished by $complete-pending-factory-reset, which both
    `run-application-loop` and `run-captive-portal-setup` call on startup.

  Reboots the device afterwards unless $reboot is false. If the device has
    no WiFi credentials embedded in the firmware, it boots into setup mode.

  Erasing marks flash entries as deleted. It is not a secure erase: someone
    with physical access can recover data from flash unless flash
    encryption is enabled.
  */
  factory-reset -> none
      --buckets/Map={:}
      --regions/List=[]
      --all-flash-regions/bool=false
      --reboot/bool=true:
    buckets.do: | path keys |
      if path is not string: throw "INVALID_ARGUMENT: bucket paths must be strings"
      if keys is not List or (keys.any: it is not string):
        throw "INVALID_ARGUMENT: bucket keys must be a list of strings"
    if (regions.any: it is not string):
      throw "INVALID_ARGUMENT: region paths must be strings"
    bucket_[RESET-PENDING-KEY_] = {
      "buckets": buckets,
      "regions": regions,
      "all-flash-regions": all-flash-regions,
    }
    complete-pending-factory-reset
    if reboot: platform_.reboot

  /**
  Finishes a factory reset that was interrupted, for example by a power
    loss.

  Returns whether a pending reset was found and completed. Every step of
    the reset is idempotent, so it is safe to run it again.
  */
  complete-pending-factory-reset -> bool:
    plan := bucket_.get RESET-PENDING-KEY_
    if plan is not Map: return false
    logger_.warn "performing factory reset"

    stores := bucket_.get STORES-KEY_ --if-absent=: []
    stores.do: | path/string |
      catch --trace: erase-store_ path

    buckets := plan.get "buckets" --if-absent=: {:}
    buckets.do: | path/string keys/List |
      catch --trace:
        bucket := platform_.open-bucket path
        keys.do: bucket.remove it

    regions := plan.get "regions" --if-absent=: []
    if plan.get "all-flash-regions": regions = platform_.list-flash-regions
    regions.do: | path/string |
      catch --trace: platform_.delete-flash-region path

    // The WiFi service is unavailable on the host. Log and continue.
    catch --trace: platform_.reset-wifi

    bucket_.remove STORES-KEY_
    bucket_.remove STATE-KEY_
    bucket_.remove WIFI-CONFIGURED-KEY_
    // Remove the plan last, so an interrupted reset is resumed.
    bucket_.remove RESET-PENDING-KEY_
    logger_.warn "factory reset completed"
    return true

  erase-store_ path/string -> none:
    bucket := platform_.open-bucket path
    keys := bucket.get STORE-INDEX-KEY --if-absent=: []
    keys.do: bucket.remove it
    bucket.remove STORE-INDEX-KEY

/**
The key under which a `ConfigStore` records the keys it has written.

Exposed so $ModeState and `ConfigStore` agree. Do not use it for data.
*/
STORE-INDEX-KEY ::= "\$zygote-keys"

/**
Extracts the embedded WiFi SSID from $config, or null if none is present.

Toit's WiFi service reads `config["wifi"]["wifi.ssid"]` (populated by
  `jag flash` and `toit tool firmware --config`), while custom configs may
  set top-level `config["wifi.ssid"]`. Checks both.
*/
extract-firmware-wifi-ssid config/firmware.FirmwareConfig -> string?:
  wifi-config := config[WIFI-CONFIG-KEY_]
  if wifi-config is Map:
    ssid := wifi-config.get WIFI-SSID-KEY_
    if ssid is string and ssid != "": return ssid
  ssid := config[WIFI-SSID-KEY_]
  return (ssid is string and ssid != "") ? ssid : null

WIFI-CONFIG-KEY_ ::= "wifi"
WIFI-SSID-KEY_   ::= "wifi.ssid"
