// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import encoding.json
import expect show *
import http
import log
import monitor
import net

import zygote show *
import zygote.portal show escape-html constant-time-equals dedupe-access-points

class MockAccessPoint:
  ssid/string
  rssi/int
  constructor .ssid .rssi:

ACCESS-POINTS ::= [
  MockAccessPoint "MyNetwork" -50,
  MockAccessPoint "Other<script>alert(1)</script>" -70,
  MockAccessPoint "MyNetwork" -80,  // Duplicate with a weaker signal.
  MockAccessPoint "" -40,           // Hidden network.
]

/** Records all log messages, so tests can check what is logged. */
class CapturingTarget implements log.Target:
  messages/List := []
  log level/int message/string names/List? keys/List? values/List? -> none:
    messages.add "$message $keys $values"

class Response:
  status/int
  headers/http.Headers
  body/string
  constructor .status .headers .body:

class PortalFixture:
  network/net.Interface
  port/int
  result/monitor.Latch := monitor.Latch
  task_/Task? := null

  constructor portal/Portal:
    network = net.open
    socket := network.tcp-listen 0
    port = socket.local-address.port
    task_ = task::
      exception := catch:
        result.set (portal.run --socket=socket)
      if exception: result.set exception

  get path/string --follow-redirects/bool=true -> Response:
    client := http.Client network
    try:
      response := client.get --host="127.0.0.1" --port=port --path=path --follow-redirects=follow-redirects
      return Response response.status-code response.headers (read-body_ response)
    finally:
      client.close

  post body/string --content-type/string="application/x-www-form-urlencoded" -> Response:
    client := http.Client network
    try:
      headers := http.Headers
      if content-type != "": headers.set "Content-Type" content-type
      response := client.post body.to-byte-array
          --host="127.0.0.1"
          --port=port
          --path="/"
          --headers=headers
      return Response response.status-code response.headers (read-body_ response)
    finally:
      client.close

  close:
    task_.cancel
    network.close

  static read-body_ response/http.Response -> string:
    bytes := #[]
    while data := response.body.read: bytes += data
    return bytes.to-string-non-throwing

with-portal portal/Portal [block]:
  fixture := PortalFixture portal
  try:
    block.call fixture
  finally:
    fixture.close

main:
  test-helpers
  test-default-pages
  test-get-submission-rejected-and-not-logged
  test-post-submission
  test-invalid-submissions
  test-setup-code
  test-custom-assets
  test-concurrent-requests

test-helpers:
  expect-equals "&lt;a href=&quot;x&quot;&gt;&amp;&#39;" (escape-html "<a href=\"x\">&'")
  expect (constant-time-equals "123456" "123456")
  expect-not (constant-time-equals "123456" "123457")
  expect-not (constant-time-equals "123456" "12345")
  expect-not (constant-time-equals "" "1")
  deduped := dedupe-access-points ACCESS-POINTS
  expect-equals 2 deduped.size
  expect-equals "MyNetwork" deduped[0].ssid
  expect-equals -50 deduped[0].rssi

test-default-pages:
  with-portal (Portal ACCESS-POINTS --assets={:}): | fixture/PortalFixture |
    response := fixture.get "/"
    expect-equals 200 response.status
    expect-equals "close" (response.headers.single "Connection")
    expect-equals "no-store" (response.headers.single "Cache-Control")
    expect-equals "nosniff" (response.headers.single "X-Content-Type-Options")
    expect-equals "text/html; charset=utf-8" (response.headers.single "Content-Type")
    expect (response.body.contains "<!DOCTYPE html>")
    expect (response.body.contains "Update WiFi settings")
    expect (response.body.contains "type=\"password\"")
    expect (response.body.contains "MyNetwork")
    expect (response.body.contains "Other&lt;script&gt;alert(1)&lt;/script&gt;")
    expect-not (response.body.contains "<script>alert(1)</script>")
    expect-not (response.body.contains "setup-code")
    expect-not (response.body.contains "{{")

    // Apple captive-portal detection.
    expect ((fixture.get "/hotspot-detect.html").body.contains "Update WiFi settings")

    // Android captive-portal detection.
    response = fixture.get "/generate_204" --no-follow-redirects
    expect-equals 302 response.status
    expect-equals "/" (response.headers.single "Location")

    response = fixture.get "/access-points.json"
    expect-equals 200 response.status
    decoded := json.decode response.body.to-byte-array
    expect-equals 2 decoded.size
    expect-equals "MyNetwork" decoded[0]["ssid"]
    expect-equals -50 decoded[0]["rssi"]

    response = fixture.get "/portal.json"
    expect-structural-equals {"setup-code-required": false, "notice": null} (json.decode response.body.to-byte-array)

    // Unknown resources return 404 without echoing the path.
    response = fixture.get "/does-not-exist<b>.txt"
    expect-equals 404 response.status
    expect-not (response.body.contains "does-not-exist")

test-get-submission-rejected-and-not-logged:
  target := CapturingTarget
  logger := log.Logger log.INFO-LEVEL target
  with-portal (Portal ACCESS-POINTS --assets={:} --logger=logger): | fixture/PortalFixture |
    response := fixture.get "/?ssid=MyNetwork&password=very-secret"
    expect-equals 405 response.status
    expect-not fixture.result.has-value
  target.messages.do: expect-not (it.contains "very-secret")

  // The default configuration does not log debug messages, which include paths.
  config := SetupConfig --ssid="s" --security=SetupSecurity.open
  expect-not (config.http-logger.level <= log.DEBUG-LEVEL)

test-post-submission:
  with-portal (Portal ACCESS-POINTS --assets={:} --notice="Could not connect to <x>."): | fixture/PortalFixture |
    expect ((fixture.get "/").body.contains "Could not connect to &lt;x&gt;.")
    response := fixture.post "ssid=%20My+Network%20&password=+p%2B12345+"
    expect-equals 200 response.status
    expect (response.body.contains "Connecting to My Network...")
    credentials := fixture.result.get
    expect credentials is Credentials
    expect-equals "My Network" credentials.ssid
    expect-equals " p+12345 " credentials.password

test-invalid-submissions:
  with-portal (Portal ACCESS-POINTS --assets={:}): | fixture/PortalFixture |
    response := fixture.post "ssid=a&password=short"
    expect-equals 400 response.status
    expect (response.body.contains "The password must be 8 to 63 characters long")
    expect (response.body.contains "<form")

    expect-equals 400 (fixture.post "ssid=++&password=").status
    expect-equals 400 (fixture.post "ssid=%ZZ").status
    expect-equals 400 (fixture.post "ssid=%FF%FE&password=").status
    expect-equals 415 (fixture.post "ssid=a" --content-type="text/plain").status
    expect-equals 415 (fixture.post "ssid=a" --content-type="").status

    expect-equals 413 (fixture.post "ssid=a&password=$("x" * 2000)").status

    expect-not fixture.result.has-value
    // The portal still works.
    expect-equals 200 (fixture.post "ssid=ok&password=").status
    expect-equals "ok" fixture.result.get.ssid

test-setup-code:
  guard := SetupCodeGuard "123456" --max-attempts=3
  with-portal (Portal ACCESS-POINTS --assets={:} --guard=guard): | fixture/PortalFixture |
    expect ((fixture.get "/").body.contains "name=\"setup-code\"")
    expect-structural-equals {"setup-code-required": true, "notice": null}
        json.decode (fixture.get "/portal.json").body.to-byte-array

    response := fixture.post "ssid=a&password="
    expect-equals 403 response.status
    expect (response.body.contains "Wrong setup code.")
    expect-equals 403 (fixture.post "ssid=a&password=&setup-code=000000").status
    response = fixture.post "ssid=a&password=&setup-code=111111"
    expect-equals 403 response.status
    expect (response.body.contains "Too many wrong setup codes")
    expect guard.is-locked

    // Even the right code is refused once locked.
    expect-equals 429 (fixture.post "ssid=a&password=&setup-code=123456").status
    expect-not fixture.result.has-value

  guard = SetupCodeGuard "123456"
  with-portal (Portal ACCESS-POINTS --assets={:} --guard=guard): | fixture/PortalFixture |
    expect-equals 403 (fixture.post "ssid=a&password=&setup-code=12345").status
    expect-equals 200 (fixture.post "ssid=a&password=&setup-code=123456").status
    expect-equals "a" fixture.result.get.ssid

test-custom-assets:
  index := """
    <html>{{css-link}}{{error}}<form method="POST">{{setup-code-field}}</form>{{access-points}}{{unknown}}</html>
    """
  assets := {
    "index.html": index.to-byte-array,
    "style.css": "body {}".to-byte-array,
    "app.js": "let x;".to-byte-array,
    "logo.svg": "<svg/>".to-byte-array,
    "font.WOFF2": #[1, 2, 3],
    "data.bin": #[4, 5],
    "page.html": #[0x1f, 0x8b, 0x08, 0x00],  // A gzip header is enough for detection.
  }
  with-portal (Portal ACCESS-POINTS --assets=assets): | fixture/PortalFixture |
    response := fixture.get "/"
    expect (response.body.contains "<link rel=\"stylesheet\" href=\"style.css\">")
    expect (response.body.contains "MyNetwork<br>")
    expect (response.body.contains "{{unknown}}")
    expect-not (response.body.contains "{{error}}")

    expect-equals "text/css; charset=utf-8" ((fixture.get "/style.css").headers.single "Content-Type")
    expect-equals "application/javascript; charset=utf-8" ((fixture.get "/app.js").headers.single "Content-Type")
    expect-equals "image/svg+xml" ((fixture.get "/logo.svg").headers.single "Content-Type")
    expect-equals "font/woff2" ((fixture.get "/font.WOFF2").headers.single "Content-Type")
    expect-equals "application/octet-stream" ((fixture.get "/data.bin").headers.single "Content-Type")
    response = fixture.get "/page.html"
    expect-equals "gzip" (response.headers.single "Content-Encoding")

    response = fixture.post "ssid=a&password=short"
    expect-equals 400 response.status
    expect (response.body.contains "<p class=\"error\">")

test-concurrent-requests:
  // Phones probe the portal with parallel requests. A request finishing
  // after the submission must not discard the submitted credentials.
  with-portal (Portal ACCESS-POINTS --assets={:}): | fixture/PortalFixture |
    done := monitor.Semaphore
    count := 6
    count.repeat:
      task::
        catch: fixture.get "/"
        done.up
    catch: fixture.post "ssid=race&password="
    count.repeat: done.down
    result := fixture.result.get
    expect result is Credentials
    expect-equals "race" result.ssid
