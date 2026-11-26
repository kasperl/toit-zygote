# Changelog

## Unreleased

### Breaking changes
- `run-captive-portal-setup` now takes a `SetupConfig` with an explicit
  `--security` (`SetupSecurity`) instead of defaulting to a hardcoded AP
  password.
- Moved the demo application (`src/main.toit`) and container entry points to
  `examples/` (`examples/app.toit`, `examples/setup.toit`, `examples/config.toit`)
  and removed `ntp` from the library's dependencies.
- Captive portal credential submission now requires `POST` with
  `application/x-www-form-urlencoded`; `GET` submissions with `ssid` or
  `password` query parameters are rejected with `405 Method Not Allowed`.
- `http` dependency bumped to `^2.12.0`.

### Deprecated
- `run-captive-portal-setup --ssid --password` is retained as a deprecated
  shim (without a default password) that logs a warning and delegates to
  `SetupConfig`.
- `run-http` is retained as a deprecated wrapper around `Portal`.

### Added
- Configurable security model in `src/config.toit`:
  - `ApSecurity.open`, `ApSecurity.shared`, `ApSecurity.per-device`
  - `PortalAuth.none`, `PortalAuth.setup-code` (constant-time check, attempt
    limit per boot)
  - `Reentry.automatic` (with `--after-failures` and `--min-outage`),
    `Reentry.manual`, `Reentry.never`
  - Presets `SetupSecurity.open`, `SetupSecurity.standard`,
    `SetupSecurity.strict`
- Per-device secret helpers in `src/device-secret.toit`:
  `derive-device-password`, `derive-device-setup-code`, and
  `read-provisioned-secret`.
- Application retry loop helper `run-application-loop` in `src/app.toit`.
- `ConfigStore` (`src/store.toit`) and crash-safe `mode.factory-reset` /
  `mode.complete-pending-factory-reset` (`src/mode.toit`) to erase
  application configuration, flash regions, saved WiFi credentials, and
  zygote state.
- `Credentials` validation (SSID length, WPA2 passphrase length / 64 hex
  digits) and failure feedback banner in the portal.
- `/portal.json` endpoint for dynamic portals.
- Hardware E2E test containers in `tests/e2e/` and expanded host test
  suites in `tests/`.

### Fixed
- Validate pending OTA firmware via `firmware.validate` once a network
  connection succeeds in either container, preventing unintended rollback on
  reboot.
- Check nested `firmware.config["wifi"]["wifi.ssid"]` (with fallback to
  top-level `firmware.config["wifi.ssid"]`) when detecting embedded WiFi
  credentials, and roll back unvalidated OTA images via `firmware.rollback`
  (with `esp32.reset` fallback) instead of `esp32.deep-sleep` so deep-sleep
  fast boot does not skip OTA rollback.
- Prevent concurrent HTTP requests in `Portal.run` from overwriting
  submitted credentials.
- Reset the retry counter and outage timer in `run-application-loop` once a
  connection succeeds, and fix the off-by-one retry count.
- Add top-level exception guards in both containers so unexpected errors
  reboot instead of leaving the device idle.
- Silence debug HTTP path logging by default so query strings cannot leak
  into logs, set a 5s read timeout, add `Cache-Control: no-store` and
  `X-Content-Type-Options: nosniff`, stop echoing 404 paths, and escape
  single quotes in HTML.
- Scan channels 1–13, deduplicate scanned SSIDs, filter hidden SSIDs, add
  UTF-8 charsets and viewport meta tags, and expand the MIME type table.
- Avoid redundant flash writes in `mark-wifi-configured`.
