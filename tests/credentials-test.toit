// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import expect show *

import zygote show Credentials

parse parameters/Map -> any:
  return Credentials.parse parameters --if-error=: | error/string | return error

main:
  credentials := parse {"ssid": "  home  ", "password": " pass word "}
  expect credentials is Credentials
  expect-equals "home" credentials.ssid
  expect-equals " pass word " credentials.password
  expect-equals "Credentials(home)" "$credentials"

  // Open networks have no password.
  expect-equals "" (parse {"ssid": "cafe"}).password
  expect-equals "" (parse {"ssid": "cafe", "password": ""}).password

  expect-equals "Please enter a network name (SSID)." (parse {"ssid": "   "})
  expect-equals "Invalid form data." (parse {:})
  expect-equals "Invalid form data." (parse {"ssid": ["a", "b"]})
  expect-equals "Invalid form data." (parse {"ssid": "a", "password": ["x", "y"]})
  expect-equals "The network name must be at most 32 bytes." (parse {"ssid": "x" * 33})
  expect (parse {"ssid": "x" * 32}) is Credentials
  // SSID limits are in bytes, not characters.
  expect (parse {"ssid": "é" * 17}) is string

  short := "The password must be 8 to 63 characters long, or empty for open networks."
  expect-equals short (parse {"ssid": "a", "password": "1234567"})
  expect (parse {"ssid": "a", "password": "12345678"}) is Credentials
  expect (parse {"ssid": "a", "password": "x" * 63}) is Credentials
  expect-equals short (parse {"ssid": "a", "password": "x" * 64})
  expect (parse {"ssid": "a", "password": "0123456789abcdefABCDEF" + ("0" * 42)}) is Credentials
  expect-equals short (parse {"ssid": "a", "password": "x" * 65})
