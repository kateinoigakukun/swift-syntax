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

import SwiftSyntax
import SwiftSyntaxBuilder
import XCTest

/// String literals made from ASCII content, which is escaped a byte at a time,
/// must be those made by escaping a character at a time.
final class StringLiteralEscapingTests: XCTestCase {
  /// The pound count and escaping by characters, as they were computed before
  /// ASCII was scanned by bytes.
  private func expectedLiteral(_ content: String) -> String {
    var countingPounds = false
    var consecutivePounds = 0
    var maxPounds = 0
    var requiresEscaping = false
    for c in content {
      switch (countingPounds, c) {
      case (false, "\""), (false, "\\"):
        countingPounds = true
        requiresEscaping = true
      case (false, _):
        continue
      case (true, _) where c.unicodeScalars.contains("#"):
        consecutivePounds += 1
        maxPounds = max(maxPounds, consecutivePounds)
      case (true, "\""), (true, "\\"):
        continue
      case (true, _):
        countingPounds = false
        consecutivePounds = 0
      }
    }
    let pounds = requiresEscaping ? String(repeating: "#", count: maxPounds + 1) : ""

    func needsEscaping(_ scalar: UnicodeScalar) -> Bool {
      if Character(scalar).isNewline {
        return true
      }
      if !scalar.isASCII || (scalar.value >= 0x20 && scalar.value < 0x7F) {
        return false
      }
      // Tabs are escaped too, in a single-line literal.
      return true
    }
    var escaped = ""
    for scalar in content.unicodeScalars {
      guard needsEscaping(scalar) else {
        escaped.unicodeScalars.append(scalar)
        continue
      }
      escaped += "\\" + pounds
      switch scalar {
      case "\r": escaped += "r"
      case "\n": escaped += "n"
      case "\t": escaped += "t"
      case "\0": escaped += "0"
      default: escaped += "u{\(String(scalar.value, radix: 16))}"
      }
    }
    return pounds + "\"" + escaped + "\"" + pounds
  }

  func testEscapesLikeCharacters() {
    var contents = [
      "", "a", "\"", "\\", "#", "\"#", "\\##", "a\"##b\"#", "\"\\#\"", "a\r\nb", "\"\r\n#", "\t", "a\tb",
      "\0", "\u{7}", "\u{7F}", "line\nline", "\r", "é", "\"é#", "e\u{301}\"#", "\u{2028}", "\u{85}",
      "\"\u{301}#", "😀\\#",
    ]
    var generator = SystemRandomNumberGenerator()
    let alphabet: [Character] = ["a", " ", "\"", "\\", "#", "\r", "\n", "\t", "\0", "\u{1}", "\u{7F}", "~", "é"]
    for _ in 0..<3000 {
      let count = Int.random(in: 0..<12, using: &generator)
      contents.append(String((0..<count).map { _ in alphabet.randomElement(using: &generator)! }))
    }
    for content in contents {
      XCTAssertEqual(
        StringLiteralExprSyntax(content: content).description,
        expectedLiteral(content),
        "\(content.debugDescription)"
      )
    }
  }
}
