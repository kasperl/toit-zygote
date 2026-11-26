// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

/** WiFi credentials submitted through the captive portal. */
class Credentials:
  /** The maximum size of an SSID in bytes. */
  static MAX-SSID-SIZE ::= 32

  ssid/string
  password/string

  constructor .ssid .password:

  /**
  Parses credentials from submitted form $parameters.

  Trims the SSID but keeps the password as is, because leading and
    trailing spaces are legal in WPA2 passphrases.

  Calls $if-error with a user-facing message if the input is invalid and
    returns its result.
  */
  static parse parameters/Map [--if-error] -> Credentials?:
    ssid := parameters.get "ssid"
    password := parameters.get "password" --if-absent=: ""
    if ssid is not string or password is not string:
      return if-error.call "Invalid form data."
    ssid = ssid.trim
    error := validate-ssid ssid
    if not error: error = validate-password password
    if error: return if-error.call error
    return Credentials ssid password

  /** Returns a user-facing error message if $ssid is invalid, or null. */
  static validate-ssid ssid/string -> string?:
    if ssid == "": return "Please enter a network name (SSID)."
    if ssid.size > MAX-SSID-SIZE: return "The network name must be at most $MAX-SSID-SIZE bytes."
    return null

  /**
  Returns a user-facing error message if $password is invalid, or null.

  Accepts the empty password (open networks), passphrases of 8 to 63
    bytes, and 64 hexadecimal digits (raw pre-shared keys).
  */
  static validate-password password/string -> string?:
    if password == "": return null
    if 8 <= password.size <= 63: return null
    if password.size == 64 and (is-hex_ password): return null
    return "The password must be 8 to 63 characters long, or empty for open networks."

  static is-hex_ text/string -> bool:
    text.to-byte-array.do: | c/int |
      is-digit := '0' <= c <= '9'
      is-lower := 'a' <= c <= 'f'
      is-upper := 'A' <= c <= 'F'
      if not (is-digit or is-lower or is-upper): return false
    return true

  /** Returns a string representation that never includes the password. */
  stringify -> string:
    return "Credentials($ssid)"
