//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2024 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

/// Simple LRU cache.
@_spi(Testing)
public struct LRUCache<Key: Hashable, Value> {
  private struct Entry {
    let key: Key
    var value: Value
    /// The index of the entry that was used after this one, or `none`.
    var newer: Int
    /// The index of the entry that was used before this one, or `none`.
    var older: Int
  }

  private static var none: Int { -1 }

  /// The index in `entries` of each key.
  private var table: [Key: Int] = [:]
  /// The entries in no particular order, linked from the newest to the oldest.
  private var entries: [Entry] = []
  private var newest = Self.none
  private var oldest = Self.none

  public let capacity: Int

  public init(capacity: Int) {
    self.capacity = capacity
  }

  public var count: Int {
    return entries.count
  }

  public subscript(key: Key) -> Value? {
    mutating get {
      guard let index = table[key] else {
        return nil
      }
      markNewest(index)
      return entries[index].value
    }

    set {
      switch (table[key], newValue) {
      case (nil, let newValue?):  // create.
        guard capacity > 0 else {
          return
        }
        let entry = Entry(key: key, value: newValue, newer: Self.none, older: Self.none)
        let index: Int
        if entries.count < capacity {
          index = entries.count
          entries.append(entry)
        } else {
          // Replace the oldest entry.
          index = oldest
          unlink(index)
          table[entries[index].key] = nil
          entries[index] = entry
        }
        table[key] = index
        linkAsNewest(index)

      case (let index?, let newValue?):  // update.
        markNewest(index)
        entries[index].value = newValue

      case (let index?, nil):  // delete.
        unlink(index)
        table[key] = nil
        // Fill the gap with the last entry.
        let last = entries.count - 1
        if index != last {
          let moved = entries[last]
          entries[index] = moved
          table[moved.key] = index
          if moved.newer == Self.none { newest = index } else { entries[moved.newer].older = index }
          if moved.older == Self.none { oldest = index } else { entries[moved.older].newer = index }
        }
        entries.removeLast()

      case (nil, nil):  // no-op.
        break
      }
    }
  }

  private mutating func markNewest(_ index: Int) {
    if index == newest {
      return
    }
    unlink(index)
    linkAsNewest(index)
  }

  private mutating func linkAsNewest(_ index: Int) {
    entries[index].newer = Self.none
    entries[index].older = newest
    if newest == Self.none { oldest = index } else { entries[newest].newer = index }
    newest = index
  }

  private mutating func unlink(_ index: Int) {
    let newer = entries[index].newer
    let older = entries[index].older
    if newer == Self.none { newest = older } else { entries[newer].older = older }
    if older == Self.none { oldest = newer } else { entries[older].newer = newer }
  }
}
