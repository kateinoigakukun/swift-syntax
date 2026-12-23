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

  private func matches(_ a: String, _ b: String) -> Bool? {
    var a = a
    var b = b
    guard let matcher = a.withUTF8({ BuildConfigurationMatcher(json: $0) }) else {
      return nil
    }
    return b.withUTF8 { matcher.matches($0) }
  }

  func testMatcherAgreesWithKey() {
    let configurations = [
      #"{"features":["b","a","c"],"targetOSs":["Linux"],"languageMode":{"components":[6]}}"#,
      #"{"features":["c","a","b"],"targetOSs":["Linux"],"languageMode":{"components":[6]}}"#,
      #"{"features":["a","b"],"targetOSs":["Linux"],"languageMode":{"components":[6]}}"#,
      #"{"features":["a","b","d"],"targetOSs":["Linux"],"languageMode":{"components":[6]}}"#,
      #"{"features":["c","a","b"],"targetOSs":["Linux"],"languageMode":{"components":[5]}}"#,
      #"{"features":["c","a","b"],"targetOSs":[],"languageMode":{"components":[6]}}"#,
      #"{"features":["Linux"],"targetOSs":["c","a","b"],"languageMode":{"components":[6]}}"#,
      #"{"features":["ab","c"],"targetOSs":["Linux"],"languageMode":{"components":[6]}}"#,
      #"{"features":["a\"b","c"],"targetOSs":["Linux"],"languageMode":{"components":[6]}}"#,
      #"{"features":["c","a\"b"],"targetOSs":["Linux"],"languageMode":{"components":[6]}}"#,
      #"{"features":["b",1,"a"],"targetOSs":["Linux"],"languageMode":{"components":[6]}}"#,
      #"{"features":["a",1,"b"],"targetOSs":["Linux"],"languageMode":{"components":[6]}}"#,
      #"{ "features" : [ "a" , "b" , "c" ], "targetOSs":["Linux"],"languageMode":{"components":[6]}}"#,
    ]
    for a in configurations {
      for b in configurations {
        XCTAssertEqual(matches(a, b), key(a) == key(b), "\(a) vs \(b)")
      }
    }
  }

  func testMatcherComparesElementsOfAnyLength() {
    // Elements around and across the eight bytes the matcher reads at a time,
    // with escapes, and with differences in their first and last bytes.
    let elements = (0...19).map { length in String(repeating: "x", count: length) } + [
      #"a\"b"#, #"\\"#, #"long\"escaped\\string\"end"#, "é😀",
    ]
    func json(_ elements: [String]) -> String {
      return #"{"features":["# + elements.map { #"""# + $0 + #"""# }.joined(separator: ",") + "]}"
    }
    let base = json(elements)
    XCTAssertEqual(matches(base, json(elements.reversed())), true)
    XCTAssertEqual(matches(base, json(elements.shuffled())), true)
    for (index, element) in elements.enumerated() where !element.isEmpty {
      for changed in ["y" + String(element.dropFirst()), String(element.dropLast()) + "y"] {
        var other = elements
        other[index] = String(changed)
        if other[index] == element || elements.contains(other[index]) { continue }
        XCTAssertEqual(matches(base, json(other)), false, "changed \(element) to \(other[index])")
      }
    }
  }

  func testMatcherRejectsDuplicates() {
    // Arrays of strings are sets, so duplicates aren't handled.
    XCTAssertNil(matches(#"{"features":["a","a"]}"#, #"{"features":["a","a"]}"#))
    XCTAssertEqual(matches(#"{"features":["a","b"]}"#, #"{"features":["a","a"]}"#), false)
  }

  func testMatcherRejectsUnexpectedInput() {
    XCTAssertNil(matches(#"{"a":["x"]"#, #"{"a":["x"]}"#))
    XCTAssertEqual(matches(#"{"a":["x"]}"#, #"{"a":["x"]"#), false)
    XCTAssertEqual(matches(#"{"a":["x"]}"#, ""), false)
  }

  func testMatcherIsReusable() throws {
    var base = #"{"features":["a","b","c"],"attributes":["x","y"],"targetPointerBitWidth":64}"#
    let matcher = try XCTUnwrap(base.withUTF8 { BuildConfigurationMatcher(json: $0) })
    let inputs: [(String, Bool)] = [
      (#"{"features":["c","b","a"],"attributes":["y","x"],"targetPointerBitWidth":64}"#, true),
      (#"{"features":["c","c","a"],"attributes":["y","x"],"targetPointerBitWidth":64}"#, false),
      (#"{"features":["b","a","c"],"attributes":["x","y"],"targetPointerBitWidth":64}"#, true),
      (#"{"features":["b","a","c"],"attributes":["x","y"],"targetPointerBitWidth":32}"#, false),
      (#"{"features":["b","a"],"attributes":["x","y","c"],"targetPointerBitWidth":64}"#, false),
      (#"{"features":["a","b","c"],"attributes":["x","y"],"targetPointerBitWidth":64,"extra":1}"#, false),
      (#"{"features":["a","b","c"],"attributes":["x","y"]}"#, false),
    ]
    for _ in 0..<3 {
      for (input, expected) in inputs {
        var input = input
        XCTAssertEqual(input.withUTF8 { matcher.matches($0) }, expected, input)
      }
    }
  }

  /// The configuration as it appears inside a JSON string literal.
  private func escaped(_ json: String) -> String {
    var result = ""
    for c in json.unicodeScalars {
      switch c {
      case "\"": result += #"\""#
      case "\\": result += #"\\"#
      default: result.unicodeScalars.append(c)
      }
    }
    return result
  }

  private func escapedMatches(_ a: String, _ b: String) -> Bool? {
    var a = escaped(a)
    guard let matcher = a.withUTF8({ BuildConfigurationMatcher(json: $0, escaped: true) }) else {
      return nil
    }
    // The escaped configuration is followed by the closing quote and more
    // input, which the matcher must stop at.
    let b = escaped(b)
    var input = b + #"","next":1}"#
    return input.withUTF8 { matcher.matchingCount(atStartOf: $0) } == b.utf8.count
  }

  func testEscapedMatcherAgreesWithMatcher() {
    let elements = [#""a""#, #""b""#, #""x\"y""#, #""a\\""#, #""\\\"""#, #""é""#, #""\u00e9""#, #""ab""#]
    var configurations: [String] = []
    for i in 0..<elements.count {
      for j in 0..<elements.count {
        let features = [elements[i], elements[j], elements[(i + 3) % elements.count]]
        configurations.append(#"{"features":[\#(features.joined(separator: ","))],"n":1}"#)
        configurations.append(#"{"features":[\#(features.reversed().joined(separator: ","))],"n":1}"#)
        configurations.append(#"{"features":[\#(features.joined(separator: ","))],"n":2}"#)
      }
    }
    configurations.append(#"{"features":["a","b"],"s":"q\"\\"}"#)
    configurations.append(#"{"features":["b","a"],"s":"q\"\\"}"#)
    configurations.append(#"{"features":["b","a"],"s":"q\\\""}"#)
    for a in configurations {
      for b in configurations {
        XCTAssertEqual(escapedMatches(a, b), matches(a, b), "\(a) \(b)")
      }
    }
  }

  func testEscapedMatcherRejectsUnexpectedInput() {
    XCTAssertEqual(escapedMatches(#"{"a":["x"]}"#, #"{"a":["x"]"#), false)
    XCTAssertEqual(escapedMatches(#"{"a":["x"]}"#, ""), false)
    // Whitespace isn't skipped after the configuration.
    XCTAssertEqual(escapedMatches(#"{"a":["x"]}"#, #"{"a":["x"]} "#), false)
  }
}
