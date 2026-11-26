// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

/**
The captive portal: a DNS server that answers every query with the
  device's address, and an HTTP server that collects WiFi credentials.
*/

import encoding.json
import encoding.url
import http
import io
import log
import net
import net.tcp
import net.udp
import system.assets

import dns_simple_server as dns

import .credentials

/** The assets bundled with the setup container. */
ASSETS_ ::= assets.decode

/** The maximum accepted size of a submitted form. */
MAX-FORM-BODY-BYTES ::= 1024

MAX-DRAIN-BYTES_ ::= 8192
READ-TIMEOUT_    ::= Duration --s=5
MAX-TASKS_       ::= 4

TEMPORARY-REDIRECTS_ ::= {
  "generate_204": "/",  // Used by Android captive portal detection.
  "gen_204": "/",       // Used by Android captive portal detection.
}

MIME-TYPES_ ::= {
  "html": "text/html; charset=utf-8",
  "htm": "text/html; charset=utf-8",
  "css": "text/css; charset=utf-8",
  "js": "application/javascript; charset=utf-8",
  "json": "application/json",
  "txt": "text/plain; charset=utf-8",
  "svg": "image/svg+xml",
  "png": "image/png",
  "jpg": "image/jpeg",
  "jpeg": "image/jpeg",
  "gif": "image/gif",
  "ico": "image/x-icon",
  "woff2": "font/woff2",
}

DEFAULT-INDEX_ ::= """
<!DOCTYPE html>
<html lang="en">
  <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>WiFi settings</title>
{{css-link}}  </head>
  <body>
    <h1>Update WiFi settings</h1>
    {{error}}
    <form method="POST" action="/">
      <label for="ssid">SSID:</label><br>
      <input type="text" id="ssid" name="ssid" required autocorrect="off" autocapitalize="none"><br>
      <label for="password">Password:</label><br>
      <input type="password" id="password" name="password" autocorrect="off" autocapitalize="none"><br>
      {{setup-code-field}}
      <br>
      <input type="submit" value="Update">
    </form>
    <p>
    {{access-points}}
  </body>
</html>
"""

DEFAULT-CONNECTING_ ::= """
<!DOCTYPE html>
<html lang="en">
  <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Connecting...</title>
{{css-link}}  </head>
  <body>
    <h1>Connecting to {{ssid}}...</h1>
    <p>The device is now trying to join the network. You can close this page.</p>
    <p>If the device cannot connect, it opens this setup network again.
      Reconnect to it to try again.</p>
  </body>
</html>
"""

SETUP-CODE-FIELD_ ::= """
<label for="setup-code">Setup code:</label><br>
      <input type="text" id="setup-code" name="setup-code" required autocomplete="off" autocorrect="off" autocapitalize="none"><br>"""

/**
Guards the setup code.

Counts wrong attempts and locks after the configured maximum. The
  counter lives in RAM and is reset by a reboot.
*/
class SetupCodeGuard:
  code_/string?
  max-attempts_/int
  failures_/int := 0

  /** Constructs a guard for $code_, or a guard that accepts anything if $code_ is null. */
  constructor .code_ --max-attempts/int=5:
    max-attempts_ = max-attempts

  /** Whether a setup code is required. */
  is-required -> bool:
    return code_ != null

  /** Whether too many wrong attempts have been made. */
  is-locked -> bool:
    return code_ != null and failures_ >= max-attempts_

  /** The number of wrong attempts so far. */
  failures -> int:
    return failures_

  /**
  Checks the $candidate code.

  Returns true if no code is required or the $candidate matches. Counts a
    failure otherwise. Always returns false when locked.
  */
  check candidate/any -> bool:
    if not code_: return true
    if is-locked: return false
    if candidate is string and (constant-time-equals candidate code_): return true
    failures_++
    return false

/**
Compares $a and $b in time that depends only on their lengths.
*/
constant-time-equals a/string b/string -> bool:
  a-bytes := a.to-byte-array
  b-bytes := b.to-byte-array
  diff := a-bytes.size ^ b-bytes.size
  n := max a-bytes.size b-bytes.size
  n.repeat: | i/int |
    x := i < a-bytes.size ? a-bytes[i] : 0
    y := i < b-bytes.size ? b-bytes[i] : 0
    diff |= x ^ y
  return diff == 0

/** Escapes the HTML special characters in $text. */
escape-html text/string -> string:
  text = text.replace --all "&" "&amp;"
  text = text.replace --all "<" "&lt;"
  text = text.replace --all ">" "&gt;"
  text = text.replace --all "\"" "&quot;"
  return text.replace --all "'" "&#39;"

/**
Removes hidden networks and duplicate SSIDs from $access-points, keeping
  the strongest signal per SSID, and sorts by signal strength.

The elements must have `ssid` and `rssi` getters, like `wifi.AccessPoint`.
*/
dedupe-access-points access-points/List -> List:
  best := {:}
  access-points.do: | ap |
    ssid/string := ap.ssid
    if ssid == "": continue.do
    existing := best.get ssid
    if not existing or existing.rssi < ap.rssi: best[ssid] = ap
  result := best.values
  result.sort --in-place: | a b | b.rssi.compare-to a.rssi
  return result

/**
The captive portal HTTP handler.

Serves the default page or the bundled assets and returns the submitted
  credentials. Only accepts credentials submitted with POST.
*/
class Portal:
  access-points_/List
  guard_/SetupCodeGuard
  notice_/string?
  assets_/Map
  logger_/log.Logger
  access-points-html_/string
  access-points-json_/ByteArray

  /**
  Constructs a portal.

  The $access-points are shown on the page. The $guard checks the setup
    code. The $notice, if given, is shown above the form, for example to
    report a failed connection attempt. The $assets override the default
    page (see the README).
  */
  constructor access-points/List
      --guard/SetupCodeGuard=(SetupCodeGuard null)
      --notice/string?=null
      --assets/Map=ASSETS_
      --logger/log.Logger=((log.default.with-name "zygote.http").with-level log.INFO-LEVEL):
    access-points_ = dedupe-access-points access-points
    guard_ = guard
    notice_ = notice
    assets_ = assets
    logger_ = logger
    access-points-html_ = (access-points_.map: "$(escape-html it.ssid)<br>").join "\n"
    access-points-json_ = json.encode (access-points_.map: {"ssid": it.ssid, "rssi": it.rssi})
    if guard_.is-required and assets_.contains "index.html":
      index := assets_["index.html"]
      if index is ByteArray and not (index.to-string-non-throwing.contains "{{setup-code-field}}"):
        logger_.warn "custom index.html lacks {{setup-code-field}}; the setup code cannot be entered"

  /** Runs the portal on $network at $port until credentials are submitted. */
  run network/tcp.Interface --port/int=80 -> Credentials:
    return run --socket=(network.tcp-listen port)

  /**
  Runs the portal on the listening $socket until credentials are
    submitted.

  Closes the $socket before returning.
  */
  run --socket/tcp.ServerSocket -> Credentials:
    server := http.Server --max-tasks=MAX-TASKS_ --read-timeout=READ-TIMEOUT_ --logger=logger_
    result/Credentials? := null
    try:
      // Closing the socket from the handler stops the server. That makes
      // `listen` throw, which is expected once we have a result.
      catch --unwind=(: not result):
        server.listen socket:: | request/http.Request writer/http.ResponseWriter |
          credentials := handle request writer
          // Concurrent requests must not overwrite the first result.
          if credentials and not result:
            result = credentials
            socket.close
    finally:
      catch: socket.close
    if not result: throw "portal stopped without credentials"
    return result

  /**
  Handles a single $request and writes the response to $writer.

  Returns the submitted credentials, or null.
  */
  handle request/http.Request writer/http.ResponseWriter -> Credentials?:
    headers := writer.headers
    headers.set "Connection" "close"
    headers.set "Cache-Control" "no-store"
    headers.set "X-Content-Type-Options" "nosniff"

    query := url.QueryString.parse request.path
    resource := query.resource
    if resource == "/" or resource == "/hotspot-detect.html":  // The latter is needed for iPhones.
      resource = "index.html"
    else if resource.starts-with "/":
      resource = resource[1..]

    TEMPORARY-REDIRECTS_.get resource --if-present=: | location/string |
      writer.redirect http.STATUS-FOUND location
      return null

    if resource == "access-points.json":
      headers.set "Content-Type" "application/json"
      writer.out.write access-points-json_
      return null

    if resource == "portal.json":
      headers.set "Content-Type" "application/json"
      writer.out.write (json.encode {
        "setup-code-required": guard_.is-required,
        "notice": notice_,
      })
      return null

    if resource == "index.html":
      if request.method == "POST": return handle-submit_ request writer
      if query.parameters.contains "ssid" or query.parameters.contains "password":
        // Credentials in URLs end up in logs and browser histories.
        write-text_ writer http.STATUS-METHOD-NOT-ALLOWED "Credentials must be submitted with POST."
        return null
      write-index_ writer http.STATUS-OK notice_
      return null

    if request.method != "GET":
      drain-bounded_ request.body
      write-text_ writer http.STATUS-METHOD-NOT-ALLOWED "Method not allowed."
      return null

    asset := assets_.get resource
    if asset:
      write-asset_ writer resource asset
      return null

    write-text_ writer http.STATUS-NOT-FOUND "Not found."
    return null

  handle-submit_ request/http.Request writer/http.ResponseWriter -> Credentials?:
    content-type := request.headers.single "Content-Type"
    if not content-type or not content-type.starts-with "application/x-www-form-urlencoded":
      drain-bounded_ request.body
      write-text_ writer http.STATUS-UNSUPPORTED-MEDIA-TYPE "Unsupported form encoding."
      return null

    length := request.content-length
    if length and length > MAX-FORM-BODY-BYTES:
      drain-bounded_ request.body
      write-text_ writer http.STATUS-PAYLOAD-TOO-LARGE "Form too large."
      return null
    body := read-bounded_ request.body
    if not body:
      drain-bounded_ request.body
      write-text_ writer http.STATUS-PAYLOAD-TOO-LARGE "Form too large."
      return null

    parameters/Map? := null
    if body.is-valid-string-content:
      catch: parameters = (url.QueryString.parse "?$body.to-string").parameters
    if not parameters:
      write-index_ writer http.STATUS-BAD-REQUEST "Invalid form data."
      return null

    if guard_.is-locked:
      write-index_ writer http.STATUS-TOO-MANY-REQUESTS
          "Too many wrong setup codes. Restart the device to try again."
      return null
    if not guard_.check (parameters.get "setup-code"):
      logger_.warn "wrong setup code" --tags={"failures": guard_.failures}
      message := guard_.is-locked
          ? "Too many wrong setup codes. Restart the device to try again."
          : "Wrong setup code."
      write-index_ writer http.STATUS-FORBIDDEN message
      return null

    credentials := Credentials.parse parameters --if-error=: | error/string |
      write-index_ writer http.STATUS-BAD-REQUEST error
      return null

    headers := writer.headers
    headers.set "Content-Type" "text/html; charset=utf-8"
    writer.out.write (substitute_ DEFAULT-CONNECTING_ {
      "ssid": escape-html credentials.ssid,
      "css-link": css-link_,
    })
    return credentials

  write-index_ writer/http.ResponseWriter status/int message/string? -> none:
    substitutions := {
      "access-points": access-points-html_,
      "css-link": css-link_,
      "error": message ? "<p class=\"error\">$(escape-html message)</p>" : "",
      "setup-code-field": guard_.is-required ? SETUP-CODE-FIELD_ : "",
    }
    template := DEFAULT-INDEX_
    asset := assets_.get "index.html"
    if asset is ByteArray and not is-gzipped_ asset:
      template = asset.to-string-non-throwing
    else if asset:
      // A gzipped custom page cannot be templated; it must use
      // /access-points.json and /portal.json instead.
      write-asset_ writer "index.html" asset --status=status
      return
    writer.headers.set "Content-Type" "text/html; charset=utf-8"
    if status != http.STATUS-OK: writer.write-headers status
    writer.out.write (substitute_ template substitutions)

  write-asset_ writer/http.ResponseWriter resource/string asset/any --status/int=http.STATUS-OK -> none:
    headers := writer.headers
    headers.set "Content-Type" (mime-type_ resource)
    if is-gzipped_ asset: headers.set "Content-Encoding" "gzip"
    if status != http.STATUS-OK: writer.write-headers status
    writer.out.write asset

  write-text_ writer/http.ResponseWriter status/int text/string -> none:
    writer.headers.set "Content-Type" "text/plain; charset=utf-8"
    writer.write-headers status
    writer.out.write text

  css-link_ -> string:
    return (assets_.contains "style.css") ? "<link rel=\"stylesheet\" href=\"style.css\">\n" : ""

  static substitute_ template/string substitutions/Map -> string:
    return template.substitute: substitutions.get it --if-absent=: "{{$it}}"

  static mime-type_ resource/string -> string:
    dot := resource.index-of --last "."
    if dot < 0: return "application/octet-stream"
    return MIME-TYPES_.get resource[dot + 1..].to-ascii-lower --if-absent=: "application/octet-stream"

  static is-gzipped_ asset/any -> bool:
    return asset is ByteArray and asset.size >= 2 and asset[0] == 0x1f and asset[1] == 0x8b

  static read-bounded_ reader/io.Reader -> ByteArray?:
    buffer := io.Buffer
    while chunk := reader.read:
      if buffer.size + chunk.size > MAX-FORM-BODY-BYTES: return null
      buffer.write chunk
    return buffer.bytes

  // Drain small rejected bodies so `http.Server` does not abort the
  // connection before flushing the error response.
  static drain-bounded_ reader/io.Reader -> none:
    drained := 0
    while chunk := reader.read:
      drained += chunk.size
      if drained > MAX-DRAIN-BYTES_: return

/**
Runs a DNS server on $network that answers all queries with the device's
  address. Runs until canceled.

Uses $socket if given, otherwise opens UDP port 53 on $network.
*/
run-dns network/net.Interface --socket/udp.Socket=(network.udp-open --port=53) -> none:
  device-ip-address := network.address
  hosts := dns.SimpleDnsServer device-ip-address
  try:
    while true:
      datagram/udp.Datagram := socket.receive
      response := hosts.lookup datagram.data
      if not response: continue
      socket.send (udp.Datagram response datagram.address)
  finally:
    socket.close
