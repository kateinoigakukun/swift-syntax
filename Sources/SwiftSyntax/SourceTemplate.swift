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

#if RESILIENT_LIBRARIES
@_implementationOnly private import _SwiftSyntaxCShims
#else
private import _SwiftSyntaxCShims
#endif

/// Source text split into words, which are its maximal runs of ASCII letters,
/// digits and underscores, and the gaps between them.
///
/// Which name an identifier has makes no difference to the structure of the tree
/// that source text is parsed into, nor to how that tree is formatted. So what was
/// made from some source text can be adapted to another one that only has other
/// words in some places. Not every word can be replaced though:
///  - Keywords can't, nor can the few other words that the parser looks for.
///  - The parser guesses that a name starting with an uppercase letter is a type,
///    so a name can only be replaced by one that agrees in this.
///  - A word next to certain characters is not an identifier by itself, like the
///    `n` in `"\n"`.
@_spi(RawSyntax)
public struct SourceWords: Sendable {
  struct Word: Sendable {
    var start: UInt32
    var end: UInt32
  }

  enum WordClass: UInt8 {
    case lowercase
    case uppercase
    case integer
    case hexadecimalInteger
    /// A word after a `$` with which it is an identifier, like `$name`.
    case afterDollar
    /// A word that can't be replaced by another one.
    case fixed
  }

  let source: [UInt8]
  let words: [Word]
  /// A hash of the gaps and of what the words start with, so that it is the same
  /// for source texts that only differ in replaceable words.
  let hash: UInt64

  /// Returns `nil` for source text that is too long to be worth remembering.
  public init?(_ source: [UInt8]) {
    guard source.count <= SourceTemplateCache.maximumSourceCount else {
      return nil
    }
    self.source = source
    var words: [Word] = []
    words.reserveCapacity(source.count / 5 + 1)
    self.hash = source.withUnsafeBufferPointer { text in
      var hash: UInt64 = 0xcbf2_9ce4_8422_2325
      var index = 0
      while index < text.count {
        let byte = text[index]
        if Self.isWordCharacter(byte) {
          let start = index
          repeat {
            index &+= 1
          } while index < text.count && Self.isWordCharacter(text[index])
          words.append(Word(start: UInt32(truncatingIfNeeded: start), end: UInt32(truncatingIfNeeded: index)))
          // Not a value that a byte in a gap has.
          let kind: UInt64 = Self.isDigit(byte) ? 0x100 : Self.isUppercase(byte) ? 0x101 : 0x102
          hash = (hash ^ kind) &* 0x0000_0100_0000_01b3
        } else {
          hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
          index &+= 1
        }
      }
      return hash ^ (hash &>> 32)
    }
    self.words = words
  }

  @inline(__always)
  static func isWordCharacter(_ byte: UInt8) -> Bool {
    return (byte | 0x20) &- UInt8(ascii: "a") < 26 || isDigit(byte) || byte == UInt8(ascii: "_")
  }

  @inline(__always)
  static func isDigit(_ byte: UInt8) -> Bool {
    return byte &- UInt8(ascii: "0") < 10
  }

  @inline(__always)
  static func isUppercase(_ byte: UInt8) -> Bool {
    return byte &- UInt8(ascii: "A") < 26
  }

  /// Whether `$` and `word` are an identifier. With only digits, they are a closure
  /// parameter.
  static func canFollowDollar(_ word: SyntaxText) -> Bool {
    return !isDigit(word[0]) && word[0] != UInt8(ascii: "_")
  }

  /// The class of a word regardless of what is around it.
  static func classify(_ word: SyntaxText) -> WordClass {
    let first = word[0]
    if isDigit(first) {
      if word.allSatisfy({ isDigit($0) }) {
        return .integer
      }
      if word.count > 2, first == UInt8(ascii: "0"), word[1] == UInt8(ascii: "x"), word[2] != UInt8(ascii: "_"),
        word.dropFirst(2).allSatisfy({ isDigit($0) || ($0 | 0x20) &- UInt8(ascii: "a") < 6 || $0 == UInt8(ascii: "_") })
      {
        return .hexadecimalInteger
      }
      return .fixed
    }
    if Keyword(word) != nil {
      return .fixed
    }
    switch word.count {
    case 1 where first == UInt8(ascii: "_"):
      return .fixed
    // Words that are not keywords but that the parser compares with.
    case 4 where word == "elif", 5 where word == "error", 7 where word == "warning", 8 where word == "metadata",
      10 where word == "visibility", 14 where word == "_accessorBlock":
      return .fixed
    default:
      return isUppercase(first) ? .uppercase : .lowercase
    }
  }
}

/// Source text, and for each word in it whether it can be replaced.
struct SourceTemplate: Sendable {
  let words: SourceWords
  let classes: [SourceWords.WordClass]

  init(_ words: SourceWords) {
    self.words = words
    self.classes = words.source.withUnsafeBufferPointer { text in
      return words.words.indices.map { Self.classify(word: $0, of: words.words, in: text) }
    }
  }

  private static func classify(
    word index: Int,
    of words: [SourceWords.Word],
    in text: UnsafeBufferPointer<UInt8>
  ) -> SourceWords.WordClass {
    let start = Int(words[index].start)
    let end = Int(words[index].end)
    // Outside of the text, use a character that has no effect.
    let previous = start > 0 ? text[start &- 1] : UInt8(ascii: "\n")
    let next = end < text.count ? text[end] : UInt8(ascii: "\n")
    guard previous < 0x80, next < 0x80 else {
      return .fixed
    }
    switch previous {
    case UInt8(ascii: "#"), UInt8(ascii: "@"), UInt8(ascii: "\\"), UInt8(ascii: "`"), 0:
      return .fixed
    case UInt8(ascii: "{") where start >= 3 && text[start &- 2] == UInt8(ascii: "u"):
      // Maybe the digits of a unicode escape sequence.
      if text[start &- 3] == UInt8(ascii: "\\") || text[start &- 3] == UInt8(ascii: "#") {
        return .fixed
      }
    case UInt8(ascii: "$"):
      // `$` can also be a part of an identifier that starts before it.
      let first = start >= 2 ? text[start &- 2] : UInt8(ascii: "\n")
      switch first {
      case UInt8(ascii: "#"), UInt8(ascii: "@"), UInt8(ascii: "\\"), UInt8(ascii: "`"), UInt8(ascii: "$"), 0, 0x80...:
        return .fixed
      default:
        if SourceWords.isWordCharacter(first) {
          return .fixed
        }
      }
    case UInt8(ascii: ".") where index > 0 && Int(words[index &- 1].end) == start &- 1:
      // Maybe a part of a floating-point literal.
      if SourceWords.isDigit(text[Int(words[index &- 1].start)]) {
        return .fixed
      }
    default:
      break
    }
    switch next {
    case UInt8(ascii: "#"), UInt8(ascii: "`"), UInt8(ascii: "$"), 0:
      return .fixed
    default:
      break
    }

    let word = SyntaxText(baseAddress: text.baseAddress! + start, count: end &- start)
    if previous == UInt8(ascii: "$") {
      return SourceWords.canFollowDollar(word) ? .afterDollar : .fixed
    }
    let wordClass = SourceWords.classify(word)
    guard wordClass == .integer || wordClass == .hexadecimalInteger else {
      return wordClass
    }
    switch previous {
    case UInt8(ascii: " "), UInt8(ascii: "\n"), UInt8(ascii: "("), UInt8(ascii: "["), UInt8(ascii: "<"),
      UInt8(ascii: ","), UInt8(ascii: ":"):
      break
    default:
      return .fixed
    }
    switch next {
    case UInt8(ascii: " "), UInt8(ascii: "\n"), UInt8(ascii: ")"), UInt8(ascii: "]"), UInt8(ascii: ","):
      return wordClass
    case UInt8(ascii: ".") where end &+ 1 < text.count && text[end &+ 1] == UInt8(ascii: "."):
      return wordClass
    default:
      return .fixed
    }
  }

  /// If `other` can be had from this source text by replacing words, the indices of
  /// the words that are different.
  func replacedWords(in other: SourceWords) -> [Int]? {
    guard words.hash == other.hash, words.words.count == other.words.count else {
      return nil
    }
    return words.source.withUnsafeBufferPointer { text -> [Int]? in
      other.source.withUnsafeBufferPointer { otherText -> [Int]? in
        func isEqual(_ start: Int, _ otherStart: Int, count: Int) -> Bool {
          return count == 0
            || SyntaxText(baseAddress: text.baseAddress! + start, count: count)
              == SyntaxText(baseAddress: otherText.baseAddress! + otherStart, count: count)
        }

        var replaced: [Int] = []
        var end = 0
        var otherEnd = 0
        for index in 0..<words.words.count {
          let word = words.words[index]
          let otherWord = other.words[index]
          let start = Int(word.start)
          let otherStart = Int(otherWord.start)
          guard start &- end == otherStart &- otherEnd, isEqual(end, otherEnd, count: start &- end) else {
            return nil
          }
          end = Int(word.end)
          otherEnd = Int(otherWord.end)
          if end &- start == otherEnd &- otherStart, isEqual(start, otherStart, count: end &- start) {
            continue
          }
          let wordClass = classes[index]
          let newText = SyntaxText(baseAddress: otherText.baseAddress! + otherStart, count: otherEnd &- otherStart)
          switch wordClass {
          case .fixed:
            return nil
          case .afterDollar:
            guard SourceWords.canFollowDollar(newText) else { return nil }
          case .lowercase, .uppercase, .integer, .hexadecimalInteger:
            guard SourceWords.classify(newText) == wordClass else { return nil }
          }
          replaced.append(index)
        }
        guard text.count &- end == otherText.count &- otherEnd, isEqual(end, otherEnd, count: text.count &- end) else {
          return nil
        }
        return replaced
      }
    }
  }
}

/// Remembers what was made from the source text of string interpolations: the tree
/// parsed from it, and the result of formatting that tree.
///
/// Macros build their expansions from a few templates, into which they interpolate
/// names. So most source texts only differ from an earlier one in some words, and
/// what was made from that one can be reused. See ``SourceWords``.
@_spi(RawSyntax)
public final class SourceTemplateCache: @unchecked Sendable {
  /// The result of formatting a tree and everything it depends on.
  private struct FormattedText {
    let text: [UInt8]
    /// Where each word of the source text starts in `text`.
    let wordStarts: [UInt32]
    let indentationWidth: Trivia
    let initialIndentation: Trivia
  }

  private struct Entry {
    /// The type as which the source text is parsed.
    let type: ObjectIdentifier
    let template: SourceTemplate
    var tree: Syntax?
    var formattedText: FormattedText?
  }

  public static let shared = SourceTemplateCache()

  static let maximumSourceCount = 32 * 1024
  /// The number of templates whose hash is the same, which is so if they only differ
  /// in words that can't be replaced.
  private static let maximumEntriesPerHash = 8
  /// An estimate of how much memory to use, after which the cache starts over.
  private static let maximumByteCount = 8 * 1024 * 1024
  /// How many bytes a tree takes for each byte of its source text.
  private static let treeBytesPerSourceByte = 26

  private let mutex = PlatformMutex.create()
  /// The entries by the hash of their source text.
  private var entries: [UInt64: [Entry]] = [:]
  private var byteCount = 0

  public init() {}

  deinit {
    mutex.destroy()
  }

  private func entries(for source: SourceWords) -> [Entry] {
    mutex.lock()
    defer { mutex.unlock() }
    return entries[source.hash] ?? []
  }

  private func update(
    for source: SourceWords,
    type: ObjectIdentifier,
    addingByteCount: Int,
    _ update: (inout Entry) -> Void
  ) {
    mutex.lock()
    defer { mutex.unlock() }
    byteCount += addingByteCount
    if byteCount > Self.maximumByteCount {
      entries.removeAll()
      byteCount = addingByteCount
    }
    var candidates = entries.removeValue(forKey: source.hash) ?? []
    if let index = candidates.firstIndex(where: { $0.type == type && $0.template.words.source == source.source }) {
      update(&candidates[index])
    } else {
      if candidates.count == Self.maximumEntriesPerHash {
        candidates.removeFirst()
      }
      var entry = Entry(type: type, template: SourceTemplate(source))
      update(&entry)
      candidates.append(entry)
    }
    entries[source.hash] = candidates
  }

  // MARK: Trees

  /// The tree that parsing `source` as `type` gives, if this can be told from
  /// the trees stored before. It has a root of its own, but can share other nodes.
  ///
  /// - Parameter makeArena: Makes the arena for a tree whose tokens parse their
  ///   trivia like those that the parser makes.
  public func tree(
    for source: SourceWords,
    type: any SyntaxProtocol.Type,
    makeArena: () -> ParsingRawSyntaxArena
  ) -> Syntax? {
    let type = ObjectIdentifier(type)
    for entry in entries(for: source) where entry.type == type {
      guard let tree = entry.tree, let replacedWords = entry.template.replacedWords(in: source) else {
        continue
      }
      let result = withExtendedLifetime(tree) {
        source.source.withUnsafeBufferPointer { text -> Syntax? in
          var replacer = WordReplacer(
            words: entry.template.words.words,
            newWords: source.words,
            replacedWords: replacedWords,
            newText: text,
            arena: makeArena()
          )
          return replacer.replaceWords(inRoot: tree.raw)
        }
      }
      if let result {
        return result
      }
    }
    return nil
  }

  /// Remembers that parsing `source` as `type` gives `tree`.
  public func store(tree: Syntax, for source: SourceWords, type: any SyntaxProtocol.Type) {
    // Asking a tree with a node whose parsing was deferred for its flags would parse it.
    guard let layout = tree.raw.layoutView, !tree.raw.hasDeferredLayout,
      layout.recursiveFlags.isDisjoint(with: [.hasError, .hasMaximumNestingLevelOverflow])
    else {
      return
    }
    let byteCount = source.source.count * Self.treeBytesPerSourceByte
    update(for: source, type: ObjectIdentifier(type), addingByteCount: byteCount) { $0.tree = tree }
  }

  // MARK: Formatted text

  /// The text that formatting `node` gives without the whitespace around it, if this
  /// can be told from the texts stored before.
  public func formattedText(
    for source: SourceWords,
    of node: Syntax,
    indentationWidth: Trivia,
    initialIndentation: Trivia
  ) -> String? {
    guard let type = node.unparsed?.type else {
      return nil
    }
    for entry in entries(for: source) where entry.type == type {
      guard let formatted = entry.formattedText, formatted.indentationWidth == indentationWidth,
        formatted.initialIndentation == initialIndentation,
        let replacedWords = entry.template.replacedWords(in: source)
      else {
        continue
      }
      if replacedWords.isEmpty {
        return String(decoding: formatted.text, as: UTF8.self)
      }
      var text: [UInt8] = []
      text.reserveCapacity(formatted.text.count + max(0, source.source.count - entry.template.words.source.count))
      var copied = 0
      for index in replacedWords {
        let word = entry.template.words.words[index]
        let newWord = source.words[index]
        let start = Int(formatted.wordStarts[index])
        text.append(contentsOf: formatted.text[copied..<start])
        text.append(contentsOf: source.source[Int(newWord.start)..<Int(newWord.end)])
        copied = start + Int(word.end - word.start)
      }
      text.append(contentsOf: formatted.text[copied...])
      return String(decoding: text, as: UTF8.self)
    }
    return nil
  }

  /// Remembers that formatting `node`, which doesn't have an error, gives `text`.
  public func store(
    formattedText text: String,
    for source: SourceWords,
    of node: Syntax,
    indentationWidth: Trivia,
    initialIndentation: Trivia
  ) {
    let text = Array(text.utf8)
    guard let type = node.unparsed?.type, let wordStarts = Self.wordStarts(of: source, inFormattedText: text) else {
      return
    }
    update(for: source, type: type, addingByteCount: source.source.count + text.count) {
      $0.formattedText = FormattedText(
        text: text,
        wordStarts: wordStarts,
        indentationWidth: indentationWidth,
        initialIndentation: initialIndentation
      )
    }
  }

  /// Finds the words of `source` in `text`. Returns `nil` if formatting changed more
  /// than whitespace between words.
  private static func wordStarts(of source: SourceWords, inFormattedText text: [UInt8]) -> [UInt32]? {
    func isWhitespace(_ byte: UInt8) -> Bool {
      return byte == UInt8(ascii: " ") || (0x09...0x0D).contains(byte)
    }
    var wordStarts: [UInt32] = []
    wordStarts.reserveCapacity(source.words.count)
    var index = 0
    var sourceIndex = 0
    /// Compares up to `sourceEnd` ignoring whitespace.
    func skipGap(to sourceEnd: Int) -> Bool {
      while sourceIndex < sourceEnd {
        let byte = source.source[sourceIndex]
        sourceIndex += 1
        if isWhitespace(byte) { continue }
        while index < text.count, isWhitespace(text[index]) { index += 1 }
        guard index < text.count, text[index] == byte else { return false }
        index += 1
      }
      while index < text.count, isWhitespace(text[index]) { index += 1 }
      return true
    }
    for word in source.words {
      guard skipGap(to: Int(word.start)) else { return nil }
      let count = Int(word.end - word.start)
      guard index + count <= text.count,
        text[index..<(index + count)] == source.source[sourceIndex..<(sourceIndex + count)]
      else {
        return nil
      }
      wordStarts.append(UInt32(index))
      index += count
      sourceIndex += count
    }
    guard skipGap(to: source.source.count), index == text.count else { return nil }
    return wordStarts
  }
}

/// Makes a copy of a tree in which some words are replaced. The parts of the tree
/// without such words are not copied, except for the root.
private struct WordReplacer {
  let words: [SourceWords.Word]
  let newWords: [SourceWords.Word]
  /// The indices of the words that are replaced.
  let replacedWords: [Int]
  let newText: UnsafeBufferPointer<UInt8>
  let arena: ParsingRawSyntaxArena

  /// The position in the source text of the original tree.
  private var offset = 0
  /// The same position in `newText`.
  private var newOffset = 0
  /// The first element in `replacedWords` that is not before `offset`.
  private var nextReplacedWord = 0

  init(
    words: [SourceWords.Word],
    newWords: [SourceWords.Word],
    replacedWords: [Int],
    newText: UnsafeBufferPointer<UInt8>,
    arena: ParsingRawSyntaxArena
  ) {
    self.words = words
    self.newWords = newWords
    self.replacedWords = replacedWords
    self.newText = newText
    self.arena = arena
  }

  /// Returns `nil` if the tree contains something for which this isn't possible.
  mutating func replaceWords(inRoot root: RawSyntax) -> Syntax? {
    guard let raw = replaceWords(inChildrenOf: root.layoutView!, kind: root.kind),
      // There might be trivia at the end that isn't in the tree.
      nextReplacedWord == replacedWords.count
    else {
      return nil
    }
    return Syntax(raw: raw, rawNodeArena: arena)
  }

  private mutating func replaceWords(inChildrenOf layout: RawSyntaxLayoutView, kind: SyntaxKind) -> RawSyntax? {
    // Only trees with errors have unexpected nodes, so the slots are in source order.
    guard layout.storage != .layoutWithUnexpected else {
      return nil
    }
    let slots = layout.realChildren
    return withUnsafeTemporaryAllocation(of: RawSyntax?.self, capacity: slots.count) { newSlots -> RawSyntax? in
      for index in 0..<slots.count {
        var child = slots[index]
        if let original = child {
          child = replaceWords(in: original)
          if child == nil {
            return nil
          }
        }
        newSlots.initializeElement(at: index, to: child)
      }
      return .makeLayout(kind: kind, childCount: slots.count, storage: layout.storage, arena: arena) { buffer in
        _ = buffer.initialize(from: newSlots)
      }
    }
  }

  private mutating func replaceWords(in raw: RawSyntax) -> RawSyntax? {
    let byteLength = Int(raw.byteLength)
    guard nextReplacedWord < replacedWords.count,
      Int(words[replacedWords[nextReplacedWord]].start) < offset &+ byteLength
    else {
      offset &+= byteLength
      newOffset &+= byteLength
      return raw
    }
    if let layout = raw.layoutView {
      return replaceWords(inChildrenOf: layout, kind: raw.kind)
    }
    let token = raw.tokenView!
    // The trivia of other tokens is not text.
    guard !token.isMaterialized, token.presence == .present, token.tokenDiagnostic == nil else {
      return nil
    }

    let newStart = newOffset
    let leadingTriviaLength = token.leadingTriviaByteLength
    let textLength = token.rawText.count
    let trailingTriviaLength = byteLength &- leadingTriviaLength &- textLength
    guard let newLeadingTriviaLength = skip(leadingTriviaLength), let newTextLength = skip(textLength),
      let newTrailingTriviaLength = skip(trailingTriviaLength)
    else {
      return nil
    }
    return .parsedToken(
      kind: token.rawKind,
      sourceBuffer: UnsafeBufferPointer(rebasing: newText[newStart...]),
      leadingTriviaByteLength: newLeadingTriviaLength,
      textByteLength: newTextLength,
      wholeTextLength: newLeadingTriviaLength &+ newTextLength &+ newTrailingTriviaLength,
      presence: .present,
      tokenDiagnostic: nil,
      arena: arena
    )
  }

  /// Skips `length` bytes of the original text and returns the corresponding number
  /// of bytes in the new one, or `nil` if they end inside of a replaced word.
  private mutating func skip(_ length: Int) -> Int? {
    let end = offset &+ length
    var newLength = length
    while nextReplacedWord < replacedWords.count {
      let index = replacedWords[nextReplacedWord]
      let word = words[index]
      guard Int(word.start) < end else {
        break
      }
      guard Int(word.end) <= end else {
        return nil
      }
      let newWord = newWords[index]
      newLength &+= Int(newWord.end &- newWord.start) &- Int(word.end &- word.start)
      nextReplacedWord &+= 1
    }
    offset = end
    newOffset &+= newLength
    return newLength
  }
}

#if SWIFTSYNTAX_VERIFY_SOURCE_TEMPLATES
// MARK: - Verification

/// What a build with `SWIFTSYNTAX_VERIFY_SOURCE_TEMPLATES` checks each time it
/// reuses something: that it is what parsing or formatting the source text gives.
/// Such a build has no use for the cache, it only finds out whether it is right.
extension SourceTemplateCache {
  /// How many trees and formatted texts were reused and found to be right.
  public nonisolated(unsafe) static var verifiedTreeCount = 0
  public nonisolated(unsafe) static var verifiedFormattedTextCount = 0

  /// Stops the process if `reused`, which was made from a remembered tree, is not
  /// the same tree as `parsed`, which the parser made from `source`.
  public static func verify(reusedTree reused: Syntax, isIdenticalTo parsed: Syntax, source: SourceWords) {
    guard isIdentical(reused.raw, parsed.raw) else {
      fatalError(
        """
        A reused tree is different from the parsed one for:
        \(String(decoding: source.source, as: UTF8.self))
        reused: \(reused.debugDescription(includeTrivia: true))
        parsed: \(parsed.debugDescription(includeTrivia: true))
        """
      )
    }
    verifiedTreeCount += 1
  }

  /// Stops the process if `reused`, which was made from a remembered text, is not
  /// `formatted`, the result of formatting the tree parsed from `source`.
  public static func verify(reusedFormattedText reused: String, isEqualTo formatted: String, source: SourceWords) {
    guard reused == formatted else {
      fatalError(
        """
        A reused formatted text is different from the formatted one for:
        \(String(decoding: source.source, as: UTF8.self))
        reused: \(reused)
        formatted: \(formatted)
        """
      )
    }
    verifiedFormattedTextCount += 1
  }

  private static func isIdentical(_ node: RawSyntax, _ other: RawSyntax) -> Bool {
    guard node.kind == other.kind, node.byteLength == other.byteLength, node.totalNodes == other.totalNodes else {
      return false
    }
    if let token = node.tokenView {
      guard let otherToken = other.tokenView else {
        return false
      }
      return token.rawKind == otherToken.rawKind && token.rawText == otherToken.rawText
        && token.presence == otherToken.presence
        && (token.tokenDiagnostic == nil) == (otherToken.tokenDiagnostic == nil)
        && token.leadingTriviaByteLength == otherToken.leadingTriviaByteLength
        && token.formLeadingTrivia() == otherToken.formLeadingTrivia()
        && token.formTrailingTrivia() == otherToken.formTrailingTrivia()
    }
    guard let layout = node.layoutView, let otherLayout = other.layoutView,
      layout.recursiveFlags == otherLayout.recursiveFlags, layout.children.count == otherLayout.children.count
    else {
      return false
    }
    for (child, otherChild) in zip(layout.children, otherLayout.children) {
      switch (child, otherChild) {
      case (nil, nil):
        break
      case (let child?, let otherChild?):
        guard isIdentical(child, otherChild) else {
          return false
        }
      default:
        return false
      }
    }
    return true
  }
}
#endif
