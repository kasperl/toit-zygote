# Zygote

In biology, the [zygote](https://en.wikipedia.org/wiki/Zygote) is the earliest
developmental stage. This library provides a two-container setup for
[Toit](https://toitlang.org)-based devices that need WiFi provisioning via a
captive portal, configurable security levels, and factory reset support.

The source code for this project is governed by a very permissive
[license](LICENSE), so feel free to copy and adapt it for your own purposes.

# Architecture

The device software is split into two containers that never run at the same
time: the **application** and the **setup** portal. Both share a
`SetupConfig` and communicate through a small flash bucket managed by
`zygote.mode`:

1. On boot, both containers check `mode.RUNNING` (via `run-application-loop`
   and `run-captive-portal-setup`). Only one stays alive; the other exits
   immediately.
2. When the device has never been configured—or when the `Reentry` policy or
   an explicit `mode.run-setup` asks for setup—the application switches state
   and reboots into setup mode.
3. The setup container opens a WiFi access point and a captive portal (DNS +
   HTTP). Once the user submits working credentials, the setup container saves
   them, marks WiFi as configured, validates any pending OTA firmware, and
   reboots back into the application.

### Validating OTA firmware

When firmware is installed over the network without Jaguar (for example with
`jag firmware update --exclude-jaguar`), the ESP-IDF bootloader marks it as
pending validation and rolls it back on the next reboot unless it is
validated. Both `run-application-loop` and `run-captive-portal-setup` call
`firmware.validate` automatically as soon as a WiFi connection succeeds.

# Choosing a security level

Provisioning security is not one knob. It consists of three independent
choices bundled in a `SetupSecurity`, which `SetupConfig` **requires** you to
choose explicitly:

1. **Access point link (`ApSecurity`)**: who can join the setup WiFi and who
   can sniff the traffic on it.
   - `ApSecurity.open`: no WiFi password. Anyone within radio range can join
     **and passively read everything typed into the portal**, including the
     user's home WiFi password, because the captive portal uses plain HTTP.
   - `ApSecurity.shared --password=…`: WPA2 with one passphrase across all
     devices. Keeps casual passers-by out, but anyone who knows the shared
     passphrase (from documentation or firmware) can join and decrypt
     captured traffic.
   - `ApSecurity.per-device --password-provider=(:: …)`: WPA2 with a unique
     passphrase per device (typically printed on the device label). Protects
     against both unauthorized joining and passive sniffing as long as the
     label stays private.

2. **Portal authorization (`PortalAuth`)**: who may submit new credentials.
   - `PortalAuth.none`: anyone who can reach the portal can submit WiFi
     credentials.
   - `PortalAuth.setup-code --code-provider=(:: …) --max-attempts=5`:
     requires a setup code (for example from a label or a device screen).
     Compared in constant time. After `max-attempts` wrong tries the portal
     locks out further submissions until the device reboots.
     - *Note on lockout:* the failure counter lives in RAM and resets on
       reboot (including when a setup timeout reboots an already-configured
       device). Persisting the counter would cause flash wear and allow an
       attacker to lock out the owner permanently.
     - *Note on open APs:* over `ApSecurity.open`, the setup code is sent in
       cleartext, so it stops opportunistic tampering but not an eavesdropper
       present during setup.

3. **Re-entry policy (`Reentry`)**: when an already-configured device reopens
   setup mode. (Devices that have never been configured, or whose saved WiFi
   credentials were erased, always open setup.)
   - `Reentry.automatic --after-failures=5 --min-outage=…`: reopens setup
     after N consecutive connection failures spanning at least `min-outage`.
     Someone who jams or deauthenticates the device for that duration can
     force it into setup mode.
   - `Reentry.manual`: reopens setup only when your application calls
     `mode.run-setup` (for example on a physical button hold).
   - `Reentry.never`: never reopens setup automatically or manually; recovery
     is via `mode.factory-reset`.

## Presets and threat matrix

| Preset | AP link | Portal auth | Re-entry | Intended use |
|---|---|---|---|---|
| `SetupSecurity.open` | `open` | `none` | `automatic` | Hobby/lab devices, demos, or devices where open initial setup is acceptable |
| `SetupSecurity.standard` | `per-device` | `none` | `automatic` (5 failures, 10 min) | Consumer devices with a per-device label password |
| `SetupSecurity.strict` | `per-device` | `setup-code` | `manual` | Devices with sensitive data, actuators, or high-trust environments |

| Threat | `open` / `none` | `shared` | `per-device` | + `setup-code` | `manual` / `never` re-entry |
|---|---|---|---|---|---|
| Passive sniffing of home WiFi password | Not protected | Weak (PSK is public) | Protected | — | — |
| Stranger reprovisions device during setup | Not protected | Weak | Protected | Protected | Smaller window |
| Attacker forces configured device into setup (jamming/deauth) | Not protected | Not protected | Not protected | — | Protected |
| Evil-twin AP impersonating the device | Not protected | Not protected | Partially (user notices wrong AP key) | Not protected | — |
| Extracting one device's flash exposes other devices | n/a | Compromised | Safe if provisioned per device; compromised if derived from a shared key | Same | n/a |

> [!WARNING]
> No portal setting makes plain-HTTP credential entry confidential on an open
> access point. If you choose `SetupSecurity.open`, anyone within WiFi range
> during provisioning can read the submitted WiFi password.

## Per-device secrets

The library provides two ways to supply a per-device password or setup code:

- **Provisioned in NVS (`read-provisioned-secret`) — strongest:** write a
  random secret to each device's flash bucket during manufacturing and print it
  on the label. Compromising one device reveals nothing about any other.
- **Derived (`derive-device-password`, `derive-device-setup-code`) — convenient:**
  computes HMAC-SHA256 from a product key and the ESP32 MAC address. Nothing
  needs to be flashed per device, **but anyone who extracts the key from one
  device's firmware can compute the secrets of all devices.** Keep the key out
  of source control and use a dedicated key per product.

# Using Zygote as a package

Add the package to your project:

``` sh
toit pkg install github.com/kasperl/toit-zygote
```

Define the configuration once in a shared file (for example `config.toit`) so
both containers use the same settings:

``` toit
import zygote show *

CONFIG ::= SetupConfig
    --ssid="my-device"
    --security=SetupSecurity.open
    // For production devices, prefer .standard or .strict:
    // --security=(SetupSecurity.standard
    //     --password-provider=(:: read-provisioned-secret --bucket-path="my-app/secrets" --key="ap-password"))
```

Your setup container (`setup.toit`):

``` toit
import zygote show run-captive-portal-setup
import .config

main:
  run-captive-portal-setup CONFIG
```

Your application container (`app.toit`):

``` toit
import net
import zygote show ConfigStore run-application-loop
import zygote.mode as mode
import .config

main:
  run-application-loop CONFIG: | network/net.Interface |
    // Your application code runs here with an active `network`.
    // Any uncaught exception closes the network and triggers a retry.
    run-app network
```

See [examples/](file:///home/cl/projects/toit-zygote/examples/app.toit) for a
complete working two-container example.

# Factory reset and `ConfigStore`

If your application stores its configuration (API tokens, calibration, user
settings) in `ConfigStore`, `mode.factory-reset` erases all of it together
with the saved WiFi credentials and zygote state:

``` toit
import zygote show ConfigStore
import zygote.mode as mode

// Reading and writing application configuration:
store := ConfigStore.open "com.example.my-app"
store["server"] = "mqtt.example.com"
store.close

// Initiating a factory reset (for example on a long button press):
mode.factory-reset
```

For buckets or flash regions that were not created through `ConfigStore`, pass
them explicitly:

``` toit
mode.factory-reset
    --buckets={"legacy-bucket": ["token", "user-id"]}
    --regions=["my-log-region"]
    // Or --all-flash-regions to delete every flash region.
```

Notes and guarantees:
- **Crash safety:** `factory-reset` writes a reset plan before erasing, and
  both `run-application-loop` and `run-captive-portal-setup` call
  `mode.complete-pending-factory-reset` on startup. A power loss mid-reset
  resumes and finishes on the next boot.
- **After reboot:** unless WiFi credentials were baked into the firmware image
  (`wifi.ssid`), the device has no WiFi configuration and reboots straight into
  setup mode. Firmware-baked WiFi credentials cannot be deleted at runtime.
- **Not a secure wipe:** erasing removes NVS entries and regions; someone with
  physical flash access may recover old bytes unless ESP32 flash encryption is
  enabled.

# Customizing the portal

You can customize the captive portal webpage by attaching an `assets` payload
to the setup container:

1. **CSS Customization:** include `style.css`. The default HTML automatically
   adds `<link rel="stylesheet" href="style.css">` via `{{css-link}}`.
2. **HTML Injection:** include `index.html` (and any images, scripts, or
   fonts). The server substitutes:
   - `{{access-points}}`: deduplicated HTML list of scanned SSIDs
   - `{{error}}`: `<p class="error">...</p>` when a connection failed or form
     input was invalid
   - `{{setup-code-field}}`: the setup-code `<input>` when `PortalAuth.setup-code`
     is active (a warning is logged at startup if a custom `index.html` omits it)
   - `{{css-link}}`: `<link rel="stylesheet" href="style.css">` if `style.css`
     is present
3. **JS Data Injection:** fetch `/access-points.json` for `[{ssid, rssi}, ...]`
   and `/portal.json` for `{"setup-code-required": bool, "notice": string?}`.
   See `assets/dynamic.html` and `assets/app.js`.

Assets may be pre-compressed with `gzip` (detected by the `0x1f 0x8b` header
and served with `Content-Encoding: gzip`). Template substitution does not run
on gzipped `index.html`; fetch `/access-points.json` and `/portal.json` via
JavaScript instead.

> [!NOTE]
> Credentials must be submitted with `POST` (`application/x-www-form-urlencoded`).
> `GET` submissions are rejected with HTTP 405 so WiFi passwords do not appear
> in URLs or logs.

Create and install an assets bundle:

``` sh
toit tool assets -e portal.assets create
toit tool assets -e portal.assets add index.html assets/index.html
toit tool assets -e portal.assets add style.css assets/style.css
jag container install setup examples/setup.toit -D jag.disabled -D jag.timeout=2m --assets portal.assets
```

# Development and deployment

For development, install [Jaguar](https://github.com/toitlang/jaguar) and
install the dependencies:

``` sh
cd examples && jag pkg install
```

Flash Jaguar onto your device (configuring default WiFi credentials with
`jag config wifi set`):

``` sh
jag flash
```

Install the setup container with Jaguar disabled and a timeout so bugs hand
control back to Jaguar:

``` sh
jag container install setup examples/setup.toit -D jag.disabled -D jag.timeout=2m
```

Iterate on the application container:

``` sh
jag container install app examples/app.toit
```

To build deployment firmware without Jaguar (using the `1c0000` OTA partition
size so both containers fit):

``` sh
make firmware
```

To verify the downloaded base envelope, pass its SHA-256 checksum via
`ENVELOPE_SHA256=<sha256> make firmware`. Then update over WiFi or flash via
serial:

``` sh
jag firmware update --exclude-jaguar build/firmware.envelope
# or
jag flash --exclude-jaguar build/firmware.envelope
```

# Testing

Run the static analyzer, host unit tests, and snapshot builds:

``` sh
make analyze test snapshots
```

Hardware end-to-end test containers and instructions live in
[tests/e2e/README.md](file:///home/cl/projects/toit-zygote/tests/e2e/README.md).

> [!NOTE]
> `pkg-dns-simple-server` logs malformed DNS packets with `catch --trace`,
> which can produce stack traces in serial logs if a client sends unexpected
> UDP traffic to port 53.

# Migrating from older versions

- Replace `src/main.toit` and `src/setup.toit` entry points with your own
  files (see `examples/`), importing `zygote`.
- Replace `run-captive-portal-setup --ssid=... --password=...` with
  `run-captive-portal-setup CONFIG`. The old signature still exists as a
  deprecated shim, except `--password` is now required (there is no default
  `"12345678"` password).
- Replace custom portal forms using `method="GET"` with `method="POST"`.
- Replace `run-http` with `(Portal access-points).run network --port=...`.
