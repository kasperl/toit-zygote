// Copyright (C) 2023 Kasper Lund.
// Use of this source code is governed by a Zero-Clause BSD license that can
// be found in the LICENSE file.

import system.storage

import .mode as mode

/**
A flash-backed key-value store for application configuration.

Everything written through a config store is erased by
  `mode.factory-reset`. Applications that keep their configuration in
  config stores get a complete factory reset without listing their keys.

The store records the keys it writes in an index entry. The index is
  written before the value, so an interrupted write never leaves a key
  that a factory reset would miss.

```
store := ConfigStore.open "com.example.my-app"
store["server"] = "mqtt.example.com"
print store["server"]
```
*/
class ConfigStore:
  bucket_/storage.Bucket
  keys_/Set

  /**
  Opens the config store with the given $path.

  The $path names a flash bucket. Use a unique, reverse-domain style name.
  */
  constructor.open path/string --state/mode.ModeState=mode.default-state:
    if path == mode.ModeState.BUCKET-PATH: throw "INVALID_ARGUMENT: reserved bucket path"
    state.register-store path
    bucket_ = state.open-bucket path
    keys_ = Set
    keys_.add-all (bucket_.get mode.STORE-INDEX-KEY --if-absent=: [])

  /** Returns the value for the $key, or null if absent. */
  get key/string -> any:
    return bucket_.get key

  /** Returns the value for the $key, or the result of calling $if-absent. */
  get key/string [--if-absent] -> any:
    return bucket_.get key --if-absent=if-absent

  /** Returns the value for the $key. Throws if absent. */
  operator [] key/string -> any:
    return bucket_[key]

  /** Stores the $value under the $key. */
  operator []= key/string value/any -> any:
    check-key_ key
    if not keys_.contains key:
      keys_.add key
      bucket_[mode.STORE-INDEX-KEY] = keys_.to-list
    bucket_[key] = value
    return value

  /** Removes the $key. */
  remove key/string -> none:
    check-key_ key
    bucket_.remove key
    if keys_.contains key:
      keys_.remove key
      bucket_[mode.STORE-INDEX-KEY] = keys_.to-list

  /** Returns the keys written through this store. */
  keys -> List:
    return keys_.to-list

  /** Closes the store. */
  close -> none:
    bucket_.close

  check-key_ key/string -> none:
    if key == mode.STORE-INDEX-KEY: throw "INVALID_ARGUMENT: reserved key"
