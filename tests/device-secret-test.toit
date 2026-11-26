// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import expect show *
import system.storage

import zygote show *

KEY ::= "0123456789abcdef0123456789abcdef".to-byte-array
ID1 ::= #[0x24, 0x0a, 0xc4, 0x00, 0x00, 0x01]
ID2 ::= #[0x24, 0x0a, 0xc4, 0x00, 0x00, 0x02]
ALPHABET ::= "23456789abcdefghijkmnpqrstuvwxyz"

main:
  test-password
  test-setup-code
  test-provisioned

test-password:
  password := derive-device-password --key=KEY --id=ID1
  expect-equals 12 password.size
  expect-equals password (derive-device-password --key=KEY --id=ID1)
  expect-not-equals password (derive-device-password --key=KEY --id=ID2)
  other-key := "fedcba9876543210fedcba9876543210".to-byte-array
  expect-not-equals password (derive-device-password --key=other-key --id=ID1)
  password.do: expect (ALPHABET.contains (string.from-rune it))

  long := derive-device-password --key=KEY --id=ID1 --length=48
  expect-equals 48 long.size
  // Longer passwords extend shorter ones.
  expect (long.starts-with password)
  expect-equals 8 (derive-device-password --key=KEY --id=ID1 --length=8).size

  // Valid WPA2 passphrases.
  expect-null (Credentials.validate-password password)
  expect-equals password (ApSecurity.per-device --password-provider=(:: password)).password

  expect-throw "INVALID_ARGUMENT: length must be 8 to 48":
    derive-device-password --key=KEY --id=ID1 --length=7
  expect-throw "INVALID_ARGUMENT: length must be 8 to 48":
    derive-device-password --key=KEY --id=ID1 --length=49
  expect-throw "INVALID_ARGUMENT: key must be at least 16 bytes":
    derive-device-password --key=#[1, 2, 3] --id=ID1

test-setup-code:
  code := derive-device-setup-code --key=KEY --id=ID1
  expect-equals 6 code.size
  code.do: expect '0' <= it <= '9'
  expect-equals code (derive-device-setup-code --key=KEY --id=ID1)
  expect-not-equals code (derive-device-setup-code --key=KEY --id=ID2)
  // The code is independent of the password.
  expect-not ((derive-device-password --key=KEY --id=ID1).contains code)

  // Zero padding keeps the length fixed.
  100.repeat: | i/int |
    id := ByteArray 6: i + it
    expect-equals 4 (derive-device-setup-code --key=KEY --id=id --digits=4).size
  expect-throw "INVALID_ARGUMENT: digits must be 4 to 12":
    derive-device-setup-code --key=KEY --id=ID1 --digits=3

test-provisioned:
  path := "zygote-test-provisioned-$(random)"
  expect-throw "provisioned secret 'pw' missing":
    read-provisioned-secret --bucket-path=path --key="pw"
  bucket := storage.Bucket.open --flash path
  try:
    bucket["pw"] = "printed-on-label"
    expect-equals "printed-on-label" (read-provisioned-secret --bucket-path=path --key="pw")
  finally:
    bucket.remove "pw"
    bucket.close
