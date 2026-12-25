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

/// What can be said about source text without parsing it.
///
/// These checks look at bytes, not at tokens. So they have to give the right
/// answer for every way in which the bytes could be split into tokens, and return
/// `false` when in doubt.
enum UnparsedSourceText {
  /// Whether the tree parsed from `text` has exactly the text `text`, and `text`
  /// doesn't end with trivia.
  ///
  /// The tree contains every token of the source text, as an unexpected node if
  /// need be. All that can get lost is the trivia before the end of the file: when
  /// there is no token, or only a missing one, that it could be attached to.
  static func isTextOfParsedTree(_ text: UnsafeBufferPointer<UInt8>) -> Bool {
    guard let last = text.last else {
      return true
    }
    // Whitespace and block comments end with one of the characters excluded here.
    // Invalid characters are trivia as well, and are not printable ASCII.
    guard last > UInt8(ascii: " "), last < 0x7F, last != UInt8(ascii: "/"), last != UInt8(ascii: "*") else {
      return false
    }
    // A byte order mark.
    if text[0] == 0xEF {
      return false
    }

    // A line comment or the end of a conflict marker in the last line.
    var index = text.count &- 1
    while index >= 0, text[index] != UInt8(ascii: "\n"), text[index] != UInt8(ascii: "\r") {
      if text[index] == UInt8(ascii: "/"), text[index &+ 1] == UInt8(ascii: "/") {
        return false
      }
      index &-= 1
    }
    if text.count &- index > 7, (1...7).allSatisfy({ text[index &+ $0] == UInt8(ascii: ">") }) {
      return false
    }

    // An unterminated block comment. If each `/*` is followed by a `*/` before the
    // next `/*`, then there is none, even if some of them are inside of string
    // literals or line comments.
    var isInComment = false
    index = 0
    let end = text.count &- 1
    while index < end {
      let byte = text[index]
      if byte == UInt8(ascii: "/"), text[index &+ 1] == UInt8(ascii: "*") {
        if isInComment {
          return false
        }
        isInComment = true
        index &+= 2
      } else if byte == UInt8(ascii: "*"), text[index &+ 1] == UInt8(ascii: "/") {
        // The last character is not a `*`, so there is one after the `/`.
        if !isInComment || text[index &+ 2] == UInt8(ascii: "*") {
          return false
        }
        isInComment = false
        index &+= 2
      } else {
        index &+= 1
      }
    }
    return !isInComment
  }

  /// Whether each newline in `text`, for which `isTextOfParsedTree` is true, is in
  /// a `TriviaPiece.newlines` in the tree parsed from it, and no other part of the
  /// tree has an effect on the indentation of a line.
  static func newlinesAreNewlineTrivia(_ text: UnsafeBufferPointer<UInt8>) -> Bool {
    func isFollowed(at index: Int, by byte: UInt8) -> Bool {
      return index &+ 1 < text.count && text[index &+ 1] == byte
    }
    var isAtStartOfLine = true
    for index in 0..<text.count {
      let byte = text[index]
      switch byte {
      case UInt8(ascii: "\n"):
        isAtStartOfLine = true
        continue
      case UInt8(ascii: "\""):
        // A multi-line string literal.
        if isFollowed(at: index, by: byte), isFollowed(at: index &+ 1, by: byte) {
          return false
        }
      case UInt8(ascii: "/"):
        // A block comment.
        if isFollowed(at: index, by: UInt8(ascii: "*")) {
          return false
        }
      case UInt8(ascii: "#"):
        // A multi-line regex literal.
        if isFollowed(at: index, by: UInt8(ascii: "/")) {
          return false
        }
      case UInt8(ascii: "<"), UInt8(ascii: ">"):
        // A conflict marker.
        if isAtStartOfLine {
          return false
        }
      case 0x0B, 0x0C, UInt8(ascii: "\r"), 0xC2, 0xE2:
        // Other newlines: vertical tab, form feed, carriage return, and the first
        // bytes of U+0085, U+2028 and U+2029.
        return false
      default:
        break
      }
      isAtStartOfLine = false
    }
    return true
  }
}
