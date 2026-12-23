//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2014 - 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@_spi(PluginMessage) @testable import SwiftCompilerPluginMessageHandling
@_spi(ExperimentalLanguageFeatures) import SwiftParser
import SwiftSyntax
import XCTest

final class ParsedSyntaxRegistryTests: XCTestCase {
  private func key(_ source: String, kind: PluginMessage.Syntax.Kind = .expression) -> ParsedSyntaxRegistry.Key {
    ParsedSyntaxRegistry.Key(
      source: source,
      kind: kind,
      swiftVersion: Parser.defaultSwiftVersion,
      languageFeatures: Parser.LanguageFeatures()
    )
  }

  /// Keys are equal exactly when their sources have the same bytes, whatever
  /// their length.
  func testKeysCompareSourceBytes() {
    let sources = [
      "", "a", "b", "ab", "abcdefg", "abcdefgh", "abcdefghi", "abcdefgh1", "abcdefgi",
      String(repeating: "x", count: 100), String(repeating: "x", count: 99) + "y",
      "é", "e\u{301}", "😀", "let x = 1",
    ]
    for lhs in sources {
      for rhs in sources {
        let lhsKey = key(lhs)
        let rhsKey = key(String(decoding: Array(rhs.utf8), as: UTF8.self))
        XCTAssertEqual(lhsKey == rhsKey, Array(lhs.utf8) == Array(rhs.utf8), "\(lhs) vs \(rhs)")
        if lhsKey == rhsKey {
          XCTAssertEqual(lhsKey.hashValue, rhsKey.hashValue)
        }
      }
    }
    XCTAssertNotEqual(key("a", kind: .expression), key("a", kind: .declaration))
  }

  /// The cache returns the tree parsed for the same source, and parses another
  /// source anew, also once older entries have been evicted.
  func testCachesBySource() {
    let registry = ParsedSyntaxRegistry(cacheCapacity: 2)
    func get(_ source: String) -> Syntax {
      registry.get(source: source, kind: .expression, swiftVersion: nil, languageFeatures: nil)
    }
    let a = get("a + 1")
    XCTAssertEqual(get("a + 1").id, a.id)
    XCTAssertEqual(get("b + 2").description, "b + 2")
    XCTAssertEqual(get("c + 3").description, "c + 3")
    XCTAssertEqual(get("b + 2").description, "b + 2")
    let again = get("a + 1")
    XCTAssertEqual(again.description, "a + 1")
    XCTAssertNotEqual(again.id, a.id)
  }
}
