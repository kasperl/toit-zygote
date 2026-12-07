// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

/**
Helpers for per-device secrets (access point passwords and setup codes).

There are two ways to get a per-device secret:

- Derived ($derive-device-password, $derive-device-setup-code): computed
  from a key in the firmware and the device's MAC address. Convenient,
  because nothing has to be provisioned per device. However, anyone who
  extracts the key from one device's firmware can compute the secrets of
  all devices. Use a key that is unique to your product and keep it out of
  source control.
- Provisioned ($read-provisioned-secret): written into flash for each
  device during manufacturing and printed on its label. This is the
  stronger option, because a secret only protects its own device.
*/

import crypto.hmac
import esp32
import system.storage

ALPHABET_ ::= "23456789abcdefghijkmnpqrstuvwxyz"  // 32 characters, no 0/1/l/o.

/**
Derives a WPA2 passphrase for this device.

Computes HMAC-SHA256 over the device $id (the WiFi MAC address by default)
  with the given $key and encodes the first $length characters with an
  alphabet that avoids ambiguous characters. Each character carries 5 bits.
*/
derive-device-password --key/ByteArray --length/int=12 --id/ByteArray?=null -> string:
  if not 8 <= length <= 48: throw "INVALID_ARGUMENT: length must be 8 to 48"
  digest := derive_ key "zygote-ap-password" id
  result := ByteArray length: | i/int |
    bit := i * 5
    // Read 16 bits starting at the byte that contains the first bit.
    word := (digest[bit / 8] << 8) | digest[bit / 8 + 1]
    ALPHABET_[(word >> (11 - bit % 8)) & 0x1f]
  return result.to-string

/**
Derives a numeric setup code with $digits digits for this device.

Uses the same derivation as $derive-device-password with a different
  label, so the code reveals nothing about the password.
*/
derive-device-setup-code --key/ByteArray --digits/int=6 --id/ByteArray?=null -> string:
  if not 4 <= digits <= 12: throw "INVALID_ARGUMENT: digits must be 4 to 12"
  digest := derive_ key "zygote-setup-code" id
  value := 0
  6.repeat: value = (value << 8) | digest[it]
  modulus := 1
  digits.repeat: modulus *= 10
  result := "$(value % modulus)"
  while result.size < digits: result = "0$result"
  return result

/**
Reads a secret provisioned into the flash bucket at $bucket-path under
  $key.

Throws if the secret is missing, so a device without a provisioned
  secret fails loudly instead of falling back to a weaker setup.
*/
read-provisioned-secret --bucket-path/string --key/string -> string:
  bucket := storage.Bucket.open --flash bucket-path
  try:
    secret := bucket.get key
    if secret is not string or secret == "": throw "provisioned secret '$key' missing"
    return secret
  finally:
    bucket.close

derive_ key/ByteArray label/string id/ByteArray? -> ByteArray:
  if key.size < 16: throw "INVALID_ARGUMENT: key must be at least 16 bytes"
  device-id := id or esp32.mac-address
  return hmac.hmac-sha256 --key=key (label.to-byte-array + #[0] + device-id)
