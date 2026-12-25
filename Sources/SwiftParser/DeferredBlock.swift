//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

@_spi(RawSyntax) internal import SwiftSyntax

extension Parser {
  /// Blocks shorter than this are parsed right away.
  private static let minimumDeferredBlockLength = 64

  /// If the parser is at the `{` of a block that extends to the end of the
  /// source, consumes the rest of the source into a node of `kind` whose children
  /// are parsed when something reads them.
  ///
  /// The parser sees the same tokens after the `{` then as it would now, up to
  /// the end of the source, so it makes the same nodes. Only if it recovers from
  /// an error in the block by taking an earlier `}` for the end of the block, the
  /// tokens after that are unexpected nodes at the end of the block, and not at
  /// the end of the root node.
  mutating func deferTrailingBlock(kind: SyntaxKind, allowInitDecl: Bool = true) -> RawSyntax? {
    guard self.defersTrailingBlock, self.at(.leftBrace), self.nestingLevel == 0, self.parseLookup == nil,
      self.currentToken.cursor.currentState == .normal
    else {
      return nil
    }
    let source = self.currentToken.cursor.input
    guard source.count >= Self.minimumDeferredBlockLength,
      BlockScanner.isBlock(source, from: self.currentToken.leadingTriviaByteLength)
    else {
      return nil
    }

    let maximumNestingLevel = self.maximumNestingLevel
    let swiftVersion = self.swiftVersion
    let languageFeatures = self.languageFeatures
    let block = RawSyntax.makeDeferredLayout(
      kind: kind,
      childCount: 3,
      text: SyntaxText(baseAddress: source.baseAddress, count: source.count),
      arena: self.arena
    ) { text in
      var parser = Parser(
        deferredBlock: UnsafeBufferPointer(start: text.baseAddress, count: text.count),
        maximumNestingLevel: maximumNestingLevel,
        swiftVersion: swiftVersion,
        languageFeatures: languageFeatures
      )
      let raw: RawSyntax
      switch kind {
      case .memberBlock:
        raw = parser.parseRemainder(into: parser.parseMemberBlock()).raw
      case .codeBlock:
        raw = parser.parseRemainder(into: parser.parseCodeBlock(allowInitDecl: allowInitDecl)).raw
      default:
        preconditionFailure("not a kind of block that can be deferred")
      }
      return (raw, parser.arena)
    }
    self.lexemes.advanceToEndOfInput(currentToken: &self.currentToken)
    return block
  }
}

/// Finds the end of a block without parsing it.
///
/// This knows just enough of Swift's lexical structure to tell which braces are
/// part of a comment or a literal. It gives up on anything that is rare or
/// difficult to tell apart from something else, like regex literals.
private struct BlockScanner {
  private let base: UnsafePointer<UInt8>
  private let end: Int
  private var index: Int

  /// Whether the `{` at `start` is closed by a `}` that is the last byte of
  /// `source`.
  static func isBlock(_ source: UnsafeBufferPointer<UInt8>, from start: Int) -> Bool {
    guard let base = source.baseAddress, start < source.count, source[source.count - 1] == UInt8(ascii: "}") else {
      return false
    }
    assert(source[start] == UInt8(ascii: "{"))
    var scanner = BlockScanner(base: base, end: source.count, index: start + 1)
    return scanner.skipCode(closing: UInt8(ascii: "}"), allowsNewlines: true, depth: 0)
      && scanner.index == source.count
  }

  private init(base: UnsafePointer<UInt8>, end: Int, index: Int) {
    self.base = base
    self.end = end
    self.index = index
  }

  /// The byte at `index + offset`, or 0 after the end of the source.
  @inline(__always)
  private func peek(_ offset: Int = 0) -> UInt8 {
    let position = index &+ offset
    return position < end ? base[position] : 0
  }

  /// Skips code until after the `closing` brace or parenthesis for one that was
  /// opened before `index`. Returns `false` if there is none.
  private mutating func skipCode(closing: UInt8, allowsNewlines: Bool, depth: Int) -> Bool {
    guard depth < 16 else { return false }
    let opening = closing == UInt8(ascii: "}") ? UInt8(ascii: "{") : UInt8(ascii: "(")
    var level = 0
    while index < end {
      let byte = base[index]
      index &+= 1
      switch byte {
      case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: " "):
        break
      case UInt8(ascii: "{"), UInt8(ascii: "("):
        if byte == opening { level &+= 1 }
      case UInt8(ascii: "}"), UInt8(ascii: ")"):
        if byte == closing {
          if level == 0 { return true }
          level &-= 1
        }
      case UInt8(ascii: "\n"), UInt8(ascii: "\r"):
        guard allowsNewlines else { return false }
      case UInt8(ascii: "\""):
        guard skipString(poundCount: 0, allowsNewlines: allowsNewlines, depth: depth) else { return false }
      case UInt8(ascii: "#"):
        var poundCount = 1
        while peek() == UInt8(ascii: "#") {
          poundCount &+= 1
          index &+= 1
        }
        if peek() == UInt8(ascii: "\"") {
          index &+= 1
          guard skipString(poundCount: poundCount, allowsNewlines: allowsNewlines, depth: depth) else {
            return false
          }
        } else if peek() == UInt8(ascii: "/") {
          return false
        }
      case UInt8(ascii: "/"):
        guard skipCommentOrOperator(allowsNewlines: allowsNewlines) else { return false }
      case UInt8(ascii: "`"):
        while peek() != UInt8(ascii: "`") {
          guard index < end, peek() != UInt8(ascii: "\n"), peek() != UInt8(ascii: "\r") else { return false }
          index &+= 1
        }
        index &+= 1
      case UInt8(ascii: "<"):
        // An editor placeholder or a conflict marker.
        guard peek() != UInt8(ascii: "#"), peek() != UInt8(ascii: "<") || peek(1) != UInt8(ascii: "<") else {
          return false
        }
      case UInt8(ascii: ">"):
        // The other kind of conflict marker, which starts with `>>>> `.
        guard peek() != UInt8(ascii: ">") || peek(1) != UInt8(ascii: ">") else {
          return false
        }
      case UInt8(ascii: "'"), 0:
        return false
      case 0x80...:
        // Outside of literals and comments, these are a part of a name or an
        // operator, but also of what the lexer handles in ways that are not worth
        // following here: curly quotes that make something like a string literal,
        // and characters that are not allowed and become trivia.
        return false
      default:
        break
      }
    }
    return false
  }

  /// Skips what a `/` before `index` starts.
  private mutating func skipCommentOrOperator(allowsNewlines: Bool) -> Bool {
    switch peek() {
    case UInt8(ascii: "/"):
      while index < end, base[index] != UInt8(ascii: "\n"), base[index] != UInt8(ascii: "\r") {
        index &+= 1
      }
      return true
    case UInt8(ascii: "*"):
      index &+= 1
      var level = 1
      while index < end {
        let byte = base[index]
        index &+= 1
        if !allowsNewlines, byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") {
          return false
        }
        if byte == UInt8(ascii: "*"), peek() == UInt8(ascii: "/") {
          index &+= 1
          level &-= 1
          if level == 0 { return true }
        } else if byte == UInt8(ascii: "/"), peek() == UInt8(ascii: "*") {
          index &+= 1
          level &+= 1
        }
      }
      return false
    case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"):
      // A regex literal doesn't start with whitespace.
      return true
    default:
      return false
    }
  }

  /// Whether there are `count` pound signs at `index`, and if so, skips them.
  @inline(__always)
  private mutating func skipPounds(_ count: Int) -> Bool {
    for offset in 0..<count where peek(offset) != UInt8(ascii: "#") {
      return false
    }
    index &+= count
    return true
  }

  /// Skips a string literal whose first quote is before `index`.
  private mutating func skipString(poundCount: Int, allowsNewlines: Bool, depth: Int) -> Bool {
    var isMultiLine = false
    if peek() == UInt8(ascii: "\""), peek(1) == UInt8(ascii: "\"") {
      // Not inside of an interpolation in a single-line string literal.
      guard allowsNewlines else { return false }
      index &+= 2
      isMultiLine = true
      // On the same line, a raw string can turn out to be a single-line one.
      guard peek() == UInt8(ascii: "\n") || peek() == UInt8(ascii: "\r") else { return false }
    }
    while index < end {
      let byte = base[index]
      index &+= 1
      switch byte {
      case UInt8(ascii: "\""):
        if isMultiLine {
          guard peek() == UInt8(ascii: "\""), peek(1) == UInt8(ascii: "\"") else { continue }
          let start = index
          index &+= 2
          if skipPounds(poundCount) { return true }
          index = start
        } else if skipPounds(poundCount) {
          return true
        }
      case UInt8(ascii: "\\"):
        guard skipPounds(poundCount) else { continue }
        if peek() == UInt8(ascii: "(") {
          index &+= 1
          guard skipCode(closing: UInt8(ascii: ")"), allowsNewlines: isMultiLine, depth: depth + 1) else {
            return false
          }
        } else if peek() != UInt8(ascii: "\n"), peek() != UInt8(ascii: "\r") {
          index &+= 1
        }
      case UInt8(ascii: "\n"), UInt8(ascii: "\r"):
        guard isMultiLine else { return false }
      default:
        break
      }
    }
    return false
  }
}
