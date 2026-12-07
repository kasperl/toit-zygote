// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

/**
The setup container: a WiFi access point with a captive portal that
  collects WiFi credentials.

```
import zygote show *
import .config  // Defines CONFIG, shared with the application.

main:
  run-captive-portal-setup CONFIG
```
*/

import log
import net
import net.tcp
import net.udp
import net.wifi

import .config
import .credentials
import .mode as mode
import .portal

/** Retained for the deprecated $(run-captive-portal-setup --ssid --password). */
DEFAULT-SSID_ ::= "mywifi"

STA-CONNECT-TIMEOUT_ ::= Duration --s=30

setup-logger_ ::= log.default.with-name "zygote.setup"

/**
The WiFi operations used by $run-captive-portal-setup.

The default implementation is $DeviceWifiDriver. Tests provide fakes.
*/
interface WifiDriver:
  /** Scans the given $channels and returns the visible access points. */
  scan channels/ByteArray -> List

  /** Establishes the setup access point with $ssid and $password. */
  establish --ssid/string --password/string -> net.Interface

  /** Opens a listening TCP socket for the captive portal HTTP server. */
  listen-http network/net.Interface -> tcp.ServerSocket

  /** Opens a UDP socket for the captive portal DNS server. */
  open-dns network/net.Interface -> udp.Socket

  /** Connects in station mode and saves the credentials. */
  connect --ssid/string --password/string -> net.Interface

/** The $WifiDriver implementation for real devices. */
class DeviceWifiDriver implements WifiDriver:
  scan channels/ByteArray -> List:
    return wifi.scan channels

  establish --ssid/string --password/string -> net.Interface:
    return wifi.establish --ssid=ssid --password=password

  listen-http network/net.Interface -> tcp.ServerSocket:
    return network.tcp-listen 80

  open-dns network/net.Interface -> udp.Socket:
    return network.udp-open --port=53

  connect --ssid/string --password/string -> net.Interface:
    return wifi.open --save --ssid=ssid --password=password

/**
Runs the captive portal WiFi setup with the given $config.

Returns immediately if the device is not in setup mode, so the setup
  container can always be installed and started.

Creates the setup access point, serves the captive portal, and tries to
  connect with the submitted credentials. On success the credentials are
  saved and the device reboots into application mode.

Devices that have never been configured stay in setup mode until the
  setup succeeds. Configured devices give up after $SetupConfig.timeout
  and reboot into application mode, so the application can retry.

If anything unexpected fails, the device reboots into application mode
  rather than staying idle.
*/
run-captive-portal-setup config/SetupConfig -> none
    --state/mode.ModeState=mode.default-state
    --driver/WifiDriver=DeviceWifiDriver
    --assets/Map=ASSETS_:
  state.complete-pending-factory-reset
  if state.is-running: return

  timeout/Duration? := null
  if state.has-wifi-configuration:
    timeout = mode.DEVELOPMENT ? config.development-timeout : config.timeout

  setup-logger_.info "starting setup" --tags={"security": "$config.security"}
  exception := catch --trace=(: it != DEADLINE-EXCEEDED-ERROR):
    run_ config timeout state driver assets
  if exception == DEADLINE-EXCEEDED-ERROR:
    setup-logger_.info "setup timed out"
  else if exception:
    setup-logger_.error "setup failed" --tags={"error": "$exception"}

  // Go back to the application and let it decide when to re-initiate the
  // setup process.
  state.run-application

/**
Deprecated. Use $(run-captive-portal-setup config) instead.

Maps an empty $password to $ApSecurity.open and any other password to
  $ApSecurity.shared, without a setup code. The $password must be given
  explicitly; there is no default password anymore.
*/
run-captive-portal-setup --ssid/string=DEFAULT-SSID_ --password/string -> none:
  setup-logger_.warn "run-captive-portal-setup --ssid --password is deprecated; use a SetupConfig"
  ap := password == "" ? ApSecurity.open : (ApSecurity.shared --password=password)
  security := SetupSecurity --ap=ap --auth=PortalAuth.none --reentry=Reentry.automatic
  run-captive-portal-setup (SetupConfig --ssid=ssid --security=security)

/**
Deprecated. Use $Portal instead.

Runs the captive-portal HTTP server on $network and returns the submitted
  credentials as a map with "ssid" and "password" entries.
*/
run-http network/net.Interface access-points/List --port/int=80 -> Map:
  credentials := (Portal access-points).run network --port=port
  return {"ssid": credentials.ssid, "password": credentials.password}

run_ config/SetupConfig timeout/Duration? state/mode.ModeState driver/WifiDriver assets/Map -> none:
  access-points := scan_ driver config.channels
  ap-password := config.security.ap.password
  auth := config.security.auth
  guard := SetupCodeGuard auth.code --max-attempts=(max 1 auth.max-attempts)
  notice/string? := null

  setup-logger_.info "establishing wifi in AP mode" --tags={"ssid": config.ssid}
  while true:
    credentials/Credentials? := null
    network-ap/net.Interface? := null
    try:
      network-ap = driver.establish --ssid=config.ssid --password=ap-password
      portal := Portal access-points
          --guard=guard
          --notice=notice
          --assets=assets
          --logger=config.http-logger
      if timeout:
        with-timeout timeout: credentials = run-captive-portal_ network-ap portal driver
      else:
        credentials = run-captive-portal_ network-ap portal driver
    finally:
      // Give the TCP stack a moment to transmit the final HTTP response
      // before tearing down the access point.
      if credentials: sleep --ms=100
      if network-ap: catch --trace: network-ap.close

    if connect_ credentials state driver: return
    notice = "Could not connect to $credentials.ssid. Please check the password and try again."

/**
Connects to the network with the given $credentials and saves them.

Returns whether the connection succeeded.
*/
connect_ credentials/Credentials state/mode.ModeState driver/WifiDriver -> bool:
  tags := {"ssid": credentials.ssid}
  setup-logger_.info "connecting to wifi in STA mode" --tags=tags
  network-sta/net.Interface? := null
  exception := catch --trace:
    with-timeout STA-CONNECT-TIMEOUT_:
      network-sta = driver.connect --ssid=credentials.ssid --password=credentials.password
  if exception or not network-sta:
    setup-logger_.warn "connecting to wifi in STA mode => failed" --tags=tags
    return false
  // The --save flag has persisted the credentials. Record that before
  // closing the interface, so a failing close does not lose the fact.
  state.on-connected
  catch --trace: network-sta.close
  setup-logger_.info "connecting to wifi in STA mode => success" --tags=tags
  return true

scan_ driver/WifiDriver channels/ByteArray -> List:
  setup-logger_.info "scanning for wifi access points"
  exception := catch --trace:
    return driver.scan channels
  setup-logger_.warn "wifi access point scan failed; continuing without scan results"
  return []

run-captive-portal_ network/net.Interface portal/Portal driver/WifiDriver -> Credentials:
  results := Task.group --required=1 [
    :: run-dns network --socket=(driver.open-dns network),
    :: portal.run --socket=(driver.listen-http network),
  ]
  credentials := results[1]  // The result of the HTTP portal.
  return credentials
