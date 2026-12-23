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

@testable import SwiftCompilerPluginMessageHandling
import XCTest

final class BuildConfigurationKeyTests: XCTestCase {
  private func key(_ json: String) -> String? {
    var json = json
    return json.withUTF8 { canonicalBuildConfigurationKey($0) }.map { String(decoding: $0, as: UTF8.self) }
  }

  func testSortsArraysOfStrings() {
    XCTAssertEqual(
      key(#"{"features":["b","a","c"],"targetOSs":["Linux"],"languageMode":{"components":[6]}}"#),
      #"{"features":["a","b","c"],"targetOSs":["Linux"],"languageMode":{"components":[6]}}"#
    )
    XCTAssertEqual(
      key(#"{"features":["c","a","b"],"attributes":["y","x"]}"#),
      key(#"{"features":["a","b","c"],"attributes":["x","y"]}"#)
    )
  }

  func testKeepsOtherArraysInOrder() {
    XCTAssertEqual(
      key(#"{"targetAtomicBitWidths":[64,8,32],"compilerVersion":{"components":[6,4,0]}}"#),
      #"{"targetAtomicBitWidths":[64,8,32],"compilerVersion":{"components":[6,4,0]}}"#
    )
    XCTAssertNotEqual(key(#"{"v":[2,1]}"#), key(#"{"v":[1,2]}"#))
    // A mixed array is kept in order.
    XCTAssertEqual(key(#"{"v":["b",1,"a"]}"#), #"{"v":["b",1,"a"]}"#)
  }

  func testDistinguishesDifferentConfigurations() {
    XCTAssertNotEqual(key(#"{"features":["a","b"]}"#), key(#"{"features":["a","c"]}"#))
    XCTAssertNotEqual(key(#"{"features":["a","b"]}"#), key(#"{"features":["ab"]}"#))
    XCTAssertNotEqual(key(#"{"features":["a"],"attributes":[]}"#), key(#"{"features":[],"attributes":["a"]}"#))
    XCTAssertNotEqual(key(#"{"endianness":"little"}"#), key(#"{"endianness":"big"}"#))
  }

  func testEscapesAndWhitespace() {
    XCTAssertEqual(key(#"{ "a" : [ "x\"y" , "a\\" ] }"#), #"{"a":["a\\","x\"y"]}"#)
    XCTAssertEqual(key(#"{"a":["é","e"]}"#), #"{"a":["e","é"]}"#)
  }

  func testRejectsUnexpectedInput() {
    XCTAssertNil(key(""))
    XCTAssertNil(key(#"{"a":["x"]"#))
    XCTAssertNil(key(#"{"a":["x"]} trailing"#))
    XCTAssertNil(key(#"{"a" ["x"]}"#))
    XCTAssertNil(key(#"{"a":["x" "y"]}"#))
  }
}
