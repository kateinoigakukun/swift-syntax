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

@_spi(Testing) import SwiftCompilerPluginMessageHandling
import XCTest

final class LRUCacheTests: XCTestCase {
  func testBasic() {
    var cache = LRUCache<String, Int>(capacity: 2)
    cache["foo"] = 0
    cache["bar"] = 1
    XCTAssertEqual(cache["foo"], 0)
    cache["baz"] = 2
    XCTAssertEqual(cache["foo"], 0)
    XCTAssertEqual(cache["bar"], nil)
    XCTAssertEqual(cache["baz"], 2)
    XCTAssertEqual(cache.count, 2)

    cache["qux"] = nil
    cache["baz"] = nil
    cache["foo"] = 10
    XCTAssertEqual(cache["foo"], 10)
    XCTAssertEqual(cache["bar"], nil)
    XCTAssertEqual(cache["baz"], nil)
    XCTAssertEqual(cache["qux"], nil)
    XCTAssertEqual(cache.count, 1)
  }

  /// Compares the cache with a simple list of its entries, newest first.
  func testAgreesWithList() {
    var generator = SystemRandomNumberGenerator()
    for capacity in [0, 1, 2, 5] {
      var cache = LRUCache<Int, Int>(capacity: capacity)
      var expected: [(key: Int, value: Int)] = []
      for step in 0..<2000 {
        let key = Int.random(in: 0..<8, using: &generator)
        let old = expected.firstIndex { $0.key == key }.map { expected.remove(at: $0) }
        switch Int.random(in: 0..<5, using: &generator) {
        case 0, 1:
          cache[key] = step
          expected.insert((key, step), at: 0)
          expected.removeLast(max(expected.count - capacity, 0))
        case 2:
          cache[key] = nil
        default:
          XCTAssertEqual(cache[key], old?.value)
          if let old { expected.insert(old, at: 0) }
        }
        XCTAssertEqual(cache.count, expected.count)
      }
      for (key, value) in expected.reversed() {
        XCTAssertEqual(cache[key], value)
      }
    }
  }
}
