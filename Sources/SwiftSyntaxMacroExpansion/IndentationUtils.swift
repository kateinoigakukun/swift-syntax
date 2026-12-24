//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2023 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

internal import SwiftBasicFormat
internal import SwiftSyntax

// MARK: SyntaxProtocol.indentationOfFirstLine

extension SyntaxProtocol {
  /// The indentation of the first line in this token.
  var indentationOfFirstLine: Trivia {
    guard let firstToken = self.firstToken(viewMode: .sourceAccurate) else {
      return Trivia()
    }
    return firstToken.indentationOfLine
  }
}

// MARK: String.indented

extension String {
  /// Indents every new line in this string by `indentation`.
  ///
  /// - Note: The first line in the string gets indented as well.
  func indented(by indentation: Trivia) -> String {
    if isEmpty || indentation.isEmpty {
      return self
    }

    var indentationText = ""
    indentation.write(to: &indentationText)

    // Work on the UTF-8 bytes instead of characters, which need grapheme
    // breaking. Every character for which `Character.isNewline` is true is a
    // single scalar of the `Control` grapheme cluster break property, or
    // CR LF, so no grapheme cluster extends into or out of it and finding
    // these scalars finds the same lines.
    var source = self
    return source.withUTF8 { bytes in
      var indented: [UInt8] = []
      indented.reserveCapacity(bytes.count + bytes.count / 8 * indentationText.utf8.count + indentationText.utf8.count)
      var lineStart = 0
      var index = 0
      while index < bytes.count {
        let newlineLength = Self.newlineLength(bytes, at: index)
        if newlineLength == 0 {
          index += 1
          continue
        }
        if index != lineStart {
          // Don’t add indentation if the line is empty.
          indented.append(contentsOf: indentationText.utf8)
        }
        indented.append(contentsOf: bytes[lineStart..<index + newlineLength])
        index += newlineLength
        lineStart = index
      }
      if lineStart < bytes.count {
        indented.append(contentsOf: indentationText.utf8)
        indented.append(contentsOf: bytes[lineStart...])
      }
      return String(decoding: indented, as: UTF8.self)
    }
  }

  /// The number of bytes of the newline character at `index` in `bytes`, or
  /// `0` if there is none. These are the characters for which
  /// `Character.isNewline` is true: LF, VT, FF, CR, CR LF, NEL, LS and PS.
  private static func newlineLength(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Int {
    switch bytes[index] {
    case 0x0A, 0x0B, 0x0C:
      return 1
    case 0x0D:
      return index + 1 < bytes.count && bytes[index + 1] == 0x0A ? 2 : 1
    case 0xC2:
      // U+0085 NEXT LINE
      return index + 1 < bytes.count && bytes[index + 1] == 0x85 ? 2 : 0
    case 0xE2:
      // U+2028 LINE SEPARATOR, U+2029 PARAGRAPH SEPARATOR
      return index + 2 < bytes.count && bytes[index + 1] == 0x80
        && (bytes[index + 2] == 0xA8 || bytes[index + 2] == 0xA9) ? 3 : 0
    default:
      return 0
    }
  }
}

// MARK: SyntaxProtocol.stripp

private class IndentationStripper: SyntaxRewriter {
  override func visit(_ token: TokenSyntax) -> TokenSyntax {
    if token.leadingTrivia.contains(where: \.isNewline) || token.trailingTrivia.contains(where: \.isNewline) {
      return
        token
        .with(\.leadingTrivia, token.leadingTrivia.removingIndentation)
        .with(\.trailingTrivia, token.trailingTrivia.removingIndentation)
    } else {
      return token
    }
  }
}

extension Trivia {
  /// Remove all indentation from the trivia.
  var removingIndentation: Trivia {
    var resultPieces: [TriviaPiece] = []
    var isAfterNewline = false
    for piece in pieces {
      if piece.isSpaceOrTab && isAfterNewline {
        // Don’t add whitespace after a newline
        continue
      }
      isAfterNewline = piece.isNewline
      resultPieces.append(piece)
    }
    return Trivia(pieces: resultPieces)
  }

  /// Remove all indentation from the last line of this trivia
  var removingIndentationOnLastLine: Trivia {
    let lastNewlineIndex = pieces.lastIndex(where: \.isNewline) ?? pieces.startIndex

    return Trivia(pieces: pieces[..<lastNewlineIndex]) + Trivia(pieces: pieces[lastNewlineIndex...]).removingIndentation
  }
}

extension SyntaxProtocol {
  /// This syntax node with all indentation removed.
  var withIndentationRemoved: Self {
    return IndentationStripper().rewrite(self).cast(Self.self)
  }
}
