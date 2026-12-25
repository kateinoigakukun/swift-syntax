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

/// Returns the JSON of a static build configuration with the elements of every
/// array of strings sorted, or `nil` if it isn't the JSON this expects.
///
/// The compiler encodes the `Set`s of a `StaticBuildConfiguration` in
/// iteration order, which differs from one request to the next even when the
/// configuration is the same. Every array of strings in a
/// `StaticBuildConfiguration` is a `Set`, so configurations with the same key
/// are equal.
func canonicalBuildConfigurationKey(_ json: UnsafeBufferPointer<UInt8>) -> [UInt8]? {
  var canonicalizer = BuildConfigurationKeyBuilder(input: json)
  canonicalizer.output.reserveCapacity(json.count)
  guard canonicalizer.value(depth: 0) else {
    return nil
  }
  canonicalizer.skipWhitespace()
  guard canonicalizer.index == json.count else {
    return nil
  }
  return canonicalizer.output
}

/// Whether a string starts at `index` of `input`: at a quote, or, if `escaped`,
/// at a quote escaped with a backslash, for JSON that is itself the content of
/// a JSON string.
@inline(__always)
private func isAtString(_ input: UnsafeBufferPointer<UInt8>, _ index: Int, escaped: Bool) -> Bool {
  guard index < input.count else {
    return false
  }
  guard escaped else {
    return input[index] == UInt8(ascii: "\"")
  }
  return input[index] == UInt8(ascii: "\\") && index + 1 < input.count && input[index + 1] == UInt8(ascii: "\"")
}

/// The index just past the end of the string that starts at `start` of `input`,
/// or `nil` if it doesn't end. See `isAtString`.
private func stringEnd(in input: UnsafeBufferPointer<UInt8>, from start: Int, escaped: Bool) -> Int? {
  guard escaped else {
    var i = start + 1
    while i < input.count {
      switch input[i] {
      case UInt8(ascii: "\""):
        return i + 1
      case UInt8(ascii: "\\"):
        i += 2
      default:
        i += 1
      }
    }
    return nil
  }
  // Every backslash starts an escape of the enclosing string. An escaped quote
  // ends the string, unless it follows an escaped backslash, which escapes the
  // next character of the string, however that is escaped in turn.
  var i = start + 2
  while i < input.count {
    guard input[i] == UInt8(ascii: "\\") else {
      i += 1
      continue
    }
    guard i + 1 < input.count else {
      return nil
    }
    switch input[i + 1] {
    case UInt8(ascii: "\""):
      return i + 2
    case UInt8(ascii: "\\"):
      i += 2
      guard i < input.count else {
        return nil
      }
      if input[i] == UInt8(ascii: "\\") {
        guard i + 1 < input.count else {
          return nil
        }
        i += input[i + 1] == UInt8(ascii: "u") ? 6 : 2
      } else {
        i += 1
      }
    case UInt8(ascii: "u"):
      i += 6
    default:
      i += 2
    }
  }
  return nil
}

private struct BuildConfigurationKeyBuilder {
  let input: UnsafeBufferPointer<UInt8>
  /// Whether the JSON is escaped as the content of a JSON string.
  var escaped = false
  var index = 0
  var output: [UInt8] = []

  /// If not `nil`, arrays of strings are collected here instead of being
  /// copied sorted, and each is replaced by `stringArrayPlaceholder` in the
  /// output.
  var stringArrays: [[Range<Int>]]? = nil

  /// Never part of valid UTF-8, so never part of the copied JSON.
  static let stringArrayPlaceholder: UInt8 = 0xFF

  init(input: UnsafeBufferPointer<UInt8>) {
    self.input = input
  }

  mutating func skipWhitespace() {
    while index < input.count {
      switch input[index] {
      case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"):
        index += 1
      default:
        return
      }
    }
  }

  /// Copies one value to the output. Returns `false` for anything unexpected.
  mutating func value(depth: Int) -> Bool {
    guard depth < 8 else { return false }
    skipWhitespace()
    guard index < input.count else { return false }
    if isAtString(input, index, escaped: escaped) {
      guard let end = stringEnd(from: index) else { return false }
      output.append(contentsOf: input[index..<end])
      index = end
      return true
    }
    switch input[index] {
    case UInt8(ascii: "{"):
      return object(depth: depth)
    case UInt8(ascii: "["):
      return array(depth: depth)
    default:
      // A number, `true`, `false` or `null`.
      let start = index
      while index < input.count {
        let byte = input[index]
        if byte == UInt8(ascii: ",") || byte == UInt8(ascii: "]") || byte == UInt8(ascii: "}")
          || byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\t")
          || byte == UInt8(ascii: "\r")
        {
          break
        }
        guard byte != UInt8(ascii: "\""), byte != UInt8(ascii: "["), byte != UInt8(ascii: "{"), !escaped || byte != UInt8(ascii: "\\") else {
          return false
        }
        index += 1
      }
      guard index > start else { return false }
      output.append(contentsOf: input[start..<index])
      return true
    }
  }

  /// The index after the closing quote of the string starting at `start`.
  func stringEnd(from start: Int) -> Int? {
    return SwiftCompilerPluginMessageHandling.stringEnd(in: input, from: start, escaped: escaped)
  }

  mutating func object(depth: Int) -> Bool {
    index += 1  // '{'
    output.append(UInt8(ascii: "{"))
    skipWhitespace()
    if index < input.count, input[index] == UInt8(ascii: "}") {
      index += 1
      output.append(UInt8(ascii: "}"))
      return true
    }
    while true {
      skipWhitespace()
      guard isAtString(input, index, escaped: escaped), let end = stringEnd(from: index) else {
        return false
      }
      output.append(contentsOf: input[index..<end])
      index = end
      skipWhitespace()
      guard index < input.count, input[index] == UInt8(ascii: ":") else { return false }
      index += 1
      output.append(UInt8(ascii: ":"))
      guard value(depth: depth + 1) else { return false }
      skipWhitespace()
      guard index < input.count else { return false }
      if input[index] == UInt8(ascii: ",") {
        index += 1
        output.append(UInt8(ascii: ","))
        continue
      }
      guard input[index] == UInt8(ascii: "}") else { return false }
      index += 1
      output.append(UInt8(ascii: "}"))
      return true
    }
  }

  mutating func array(depth: Int) -> Bool {
    index += 1  // '['
    output.append(UInt8(ascii: "["))
    skipWhitespace()
    if index < input.count, input[index] == UInt8(ascii: "]") {
      index += 1
      output.append(UInt8(ascii: "]"))
      return true
    }
    // Arrays of strings are copied sorted; any other array in order.
    var strings: [Range<Int>] = []
    let outputStart = output.count
    var allStrings = true
    while true {
      skipWhitespace()
      guard index < input.count else { return false }
      if allStrings, isAtString(input, index, escaped: escaped), let end = stringEnd(from: index) {
        strings.append(index..<end)
        index = end
      } else {
        if allStrings {
          // Copy the strings seen so far in order, then continue in order.
          allStrings = false
          for (offset, range) in strings.enumerated() {
            if offset > 0 { output.append(UInt8(ascii: ",")) }
            output.append(contentsOf: input[range])
          }
          if !strings.isEmpty { output.append(UInt8(ascii: ",")) }
        }
        guard value(depth: depth + 1) else { return false }
      }
      skipWhitespace()
      guard index < input.count else { return false }
      if input[index] == UInt8(ascii: ",") {
        index += 1
        if !allStrings { output.append(UInt8(ascii: ",")) }
        continue
      }
      guard input[index] == UInt8(ascii: "]") else { return false }
      index += 1
      break
    }
    if allStrings, stringArrays != nil {
      assert(output.count == outputStart)
      output.removeLast()  // '['
      output.append(Self.stringArrayPlaceholder)
      stringArrays!.append(strings)
      return true
    }
    if allStrings {
      assert(output.count == outputStart)
      let base = input.baseAddress!
      strings.sort { lhs, rhs in
        let common = min(lhs.count, rhs.count)
        for i in 0..<common {
          let l = base[lhs.lowerBound + i]
          let r = base[rhs.lowerBound + i]
          if l != r { return l < r }
        }
        return lhs.count < rhs.count
      }
      for (offset, range) in strings.enumerated() {
        if offset > 0 { output.append(UInt8(ascii: ",")) }
        output.append(contentsOf: input[range])
      }
    }
    output.append(UInt8(ascii: "]"))
    return true
  }
}

/// Recognizes a static build configuration that is the same as a given one,
/// with the elements of its arrays of strings in any order.
///
/// The compiler sends the same configuration with every request, in a
/// different order each time. This checks that in a single pass without
/// sorting or allocating, unlike `canonicalBuildConfigurationKey`.
final class BuildConfigurationMatcher {
  private struct StringArray {
    /// The elements, as ranges in `storage`.
    let elements: UnsafeMutableBufferPointer<Range<Int>>
    /// Open addressing hash table of `elements`: index + 1, or 0 if empty.
    let table: UnsafeMutableBufferPointer<Int32>
    /// The first index of this array's elements in `seen`.
    let seenOffset: Int
  }

  /// A copy of the JSON this matches, which the elements point into.
  private let storage: UnsafeMutableBufferPointer<UInt8>
  /// The JSON with whitespace removed and each array of strings replaced by
  /// `BuildConfigurationKeyBuilder.stringArrayPlaceholder`.
  private let skeleton: [UInt8]
  /// The ranges of `skeleton` between its placeholders.
  private let segments: [Range<Int>]
  private let stringArrays: [StringArray]
  /// For each element of each array of strings, the last `generation` in
  /// which it was seen.
  private let seen: UnsafeMutableBufferPointer<UInt32>
  private var generation: UInt32 = 0
  /// Whether this matches JSON that is escaped as the content of a JSON
  /// string, as the configuration is in a request.
  let escaped: Bool

  /// Returns `nil` if `json` isn't the JSON `canonicalBuildConfigurationKey`
  /// expects, or if an array of strings has duplicate elements.
  ///
  /// If `escaped`, `json` is escaped as the content of a JSON string, and so
  /// is what this matches.
  init?(json: UnsafeBufferPointer<UInt8>, escaped: Bool = false) {
    let storage = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: max(json.count, 1))
    _ = storage.initialize(from: json)
    let copy = UnsafeBufferPointer(rebasing: UnsafeBufferPointer(storage)[0..<json.count])
    var builder = BuildConfigurationKeyBuilder(input: copy)
    builder.escaped = escaped
    builder.stringArrays = []
    var valid = builder.value(depth: 0)
    if valid {
      builder.skipWhitespace()
      valid = builder.index == copy.count
    }
    guard valid else {
      storage.deallocate()
      return nil
    }
    var stringArrays: [StringArray] = []
    var seenCount = 0
    for elements in builder.stringArrays! {
      var capacity = 4
      while capacity < elements.count * 2 { capacity *= 2 }
      let table = UnsafeMutableBufferPointer<Int32>.allocate(capacity: capacity)
      table.initialize(repeating: 0)
      let ranges = UnsafeMutableBufferPointer<Range<Int>>.allocate(capacity: max(elements.count, 1))
      _ = ranges.initialize(from: elements)
      stringArrays.append(StringArray(elements: ranges, table: table, seenOffset: seenCount))
      for (i, element) in elements.enumerated() {
        var slot = Self.hash(copy, element) & (capacity - 1)
        while table[slot] != 0 {
          if Self.equal(copy, elements[Int(table[slot]) - 1], copy, element) {
            Self.deallocate(storage: storage, stringArrays: stringArrays)
            return nil
          }
          slot = (slot + 1) & (capacity - 1)
        }
        table[slot] = Int32(i + 1)
      }
      seenCount += elements.count
    }
    self.storage = storage
    self.skeleton = builder.output
    var segments: [Range<Int>] = []
    var segmentStart = 0
    for (i, byte) in builder.output.enumerated() where byte == BuildConfigurationKeyBuilder.stringArrayPlaceholder {
      segments.append(segmentStart..<i)
      segmentStart = i + 1
    }
    segments.append(segmentStart..<builder.output.count)
    self.segments = segments
    self.stringArrays = stringArrays
    self.seen = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: max(seenCount, 1))
    self.seen.initialize(repeating: 0)
    self.escaped = escaped
  }

  deinit {
    Self.deallocate(storage: storage, stringArrays: stringArrays)
    seen.deallocate()
  }

  private static func deallocate(storage: UnsafeMutableBufferPointer<UInt8>, stringArrays: [StringArray]) {
    storage.deallocate()
    for stringArray in stringArrays {
      stringArray.elements.deallocate()
      stringArray.table.deallocate()
    }
  }

  // Elements are hashed and compared eight bytes at a time, which takes a step
  // or two for a typical element rather than one per byte.

  @inline(__always)
  private static func loadWord(_ base: UnsafePointer<UInt8>, _ offset: Int) -> UInt64 {
    return UInt64(littleEndian: UnsafeRawPointer(base + offset).loadUnaligned(as: UInt64.self))
  }

  /// The high bit of each byte of `word` that is equal to `byte`, and no others.
  @inline(__always)
  private static func bytesEqual(_ word: UInt64, _ byte: UInt8) -> UInt64 {
    let low7: UInt64 = 0x7F7F_7F7F_7F7F_7F7F
    let x = word ^ (0x0101_0101_0101_0101 &* UInt64(byte))
    return ~(((x & low7) &+ low7) | x) & 0x8080_8080_8080_8080
  }

  @inline(__always)
  private static func mix(_ h: UInt64, _ word: UInt64) -> UInt64 {
    return (h ^ word) &* 0x9E37_79B9_7F4A_7C15
  }

  /// The hash of the bytes of `base` in `range`.
  static func hash(_ base: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> Int {
    var h = hashSeed
    guard let pointer = base.baseAddress else {
      return finishHash(h, count: range.count)
    }
    var i = range.lowerBound
    while i &+ 8 <= range.upperBound {
      h = mix(h, loadWord(pointer, i))
      i &+= 8
    }
    if i < range.upperBound {
      h = mix(h, partialWord(base, i, count: range.upperBound &- i))
    }
    return finishHash(h, count: range.count)
  }

  @inline(__always)
  private static var hashSeed: UInt64 { 0xCBF2_9CE4_8422_2325 }

  @inline(__always)
  private static func finishHash(_ h: UInt64, count: Int) -> Int {
    let h = mix(h, UInt64(truncatingIfNeeded: count))
    return Int(truncatingIfNeeded: h ^ (h &>> 32))
  }

  /// The `count` (less than 8) bytes of `base` from `offset` in a word, with
  /// the other bytes zero.
  @inline(__always)
  private static func partialWord(_ base: UnsafeBufferPointer<UInt8>, _ offset: Int, count: Int) -> UInt64 {
    let pointer = base.baseAddress!
    if offset &+ 8 <= base.count {
      // A whole word stays within `base`.
      return loadWord(pointer, offset) & ~(UInt64.max &<< UInt64(truncatingIfNeeded: count &* 8))
    }
    var word: UInt64 = 0
    var shift: UInt64 = 0
    for i in offset..<(offset &+ count) {
      word |= UInt64(truncatingIfNeeded: pointer[i]) &<< shift
      shift &+= 8
    }
    return word
  }

  /// The index just past the closing quote of the string whose opening quote is
  /// at `start` in `input`, and the hash of the string's bytes including its
  /// quotes, as `hash` computes it, or `nil` if the string doesn't end.
  ///
  /// This finds the end and hashes in one pass, a word at a time.
  @inline(__always)
  fileprivate static func scanString(in input: UnsafeBufferPointer<UInt8>, from start: Int) -> (end: Int, hash: Int)? {
    let pointer = input.baseAddress!
    let count = input.count
    var h = hashSeed
    var i = start
    // The opening quote, the first byte of the first word, doesn't end it.
    var ignored: UInt64 = 0x80
    while i &+ 8 <= count {
      let word = loadWord(pointer, i)
      let marks = (bytesEqual(word, UInt8(ascii: "\"")) | bytesEqual(word, UInt8(ascii: "\\"))) & ~ignored
      ignored = 0
      if marks == 0 {
        h = mix(h, word)
        i &+= 8
        continue
      }
      let index = marks.trailingZeroBitCount &>> 3
      guard pointer[i &+ index] == UInt8(ascii: "\"") else {
        // An escape, which the general path below handles.
        break
      }
      let end = i &+ index &+ 1
      let kept = end &- i
      h = mix(h, kept == 8 ? word : word & ~(UInt64.max &<< UInt64(truncatingIfNeeded: kept &* 8)))
      return (end, finishHash(h, count: end &- start))
    }
    guard let end = stringEnd(in: input, from: start) else {
      return nil
    }
    return (end, hash(input, start..<end))
  }

  /// Like `scanString`, for a string of JSON that is escaped as the content of
  /// a JSON string, which starts and ends with an escaped quote.
  @inline(__always)
  fileprivate static func scanEscapedString(
    in input: UnsafeBufferPointer<UInt8>,
    from start: Int
  ) -> (end: Int, hash: Int)? {
    let pointer = input.baseAddress!
    let count = input.count
    var h = hashSeed
    var i = start
    // The backslash of the opening quote doesn't end it.
    var ignored: UInt64 = 0x80
    while i &+ 8 <= count {
      let word = loadWord(pointer, i)
      let marks = bytesEqual(word, UInt8(ascii: "\\")) & ~ignored
      ignored = 0
      if marks == 0 {
        h = mix(h, word)
        i &+= 8
        continue
      }
      let backslash = i &+ (marks.trailingZeroBitCount &>> 3)
      guard backslash &+ 1 < count, pointer[backslash &+ 1] == UInt8(ascii: "\"") else {
        // Another escape, which the general path below handles.
        break
      }
      let end = backslash &+ 2
      let kept = end &- i
      if kept <= 8 {
        h = mix(h, kept == 8 ? word : word & ~(UInt64.max &<< UInt64(truncatingIfNeeded: kept &* 8)))
      } else {
        h = mix(h, word)
        h = mix(h, partialWord(input, i &+ 8, count: kept &- 8))
      }
      return (end, finishHash(h, count: end &- start))
    }
    guard let end = SwiftCompilerPluginMessageHandling.stringEnd(in: input, from: start, escaped: true) else {
      return nil
    }
    return (end, hash(input, start..<end))
  }

  /// Whether the bytes of `lhsBase` in `lhs` are those of `rhsBase` in `rhs`.
  static func equal(
    _ lhsBase: UnsafeBufferPointer<UInt8>,
    _ lhs: Range<Int>,
    _ rhsBase: UnsafeBufferPointer<UInt8>,
    _ rhs: Range<Int>
  ) -> Bool {
    guard lhs.count == rhs.count else {
      return false
    }
    let count = lhs.count
    guard count != 0 else {
      return true
    }
    let l = lhsBase.baseAddress! + lhs.lowerBound
    let r = rhsBase.baseAddress! + rhs.lowerBound
    var i = 0
    while i &+ 8 <= count {
      if loadWord(l, i) != loadWord(r, i) {
        return false
      }
      i &+= 8
    }
    if i < count {
      return partialWord(lhsBase, lhs.lowerBound &+ i, count: count &- i)
        == partialWord(rhsBase, rhs.lowerBound &+ i, count: count &- i)
    }
    return true
  }

  /// The index just past the closing quote of the string whose opening quote is
  /// at `start` in `input`, or `nil` if the string doesn't end.
  fileprivate static func stringEnd(in input: UnsafeBufferPointer<UInt8>, from start: Int) -> Int? {
    let pointer = input.baseAddress!
    let count = input.count
    var i = start &+ 1
    while true {
      // Skip a word at a time to the next quote or backslash.
      if i &+ 8 <= count {
        let word = loadWord(pointer, i)
        let marks = bytesEqual(word, UInt8(ascii: "\"")) | bytesEqual(word, UInt8(ascii: "\\"))
        if marks == 0 {
          i &+= 8
          continue
        }
        i &+= marks.trailingZeroBitCount / 8
      } else {
        guard i < count else {
          return nil
        }
        let byte = pointer[i]
        if byte != UInt8(ascii: "\"") && byte != UInt8(ascii: "\\") {
          i &+= 1
          continue
        }
      }
      if pointer[i] == UInt8(ascii: "\"") {
        return i &+ 1
      }
      // A backslash escapes the next byte.
      guard i &+ 1 < count else {
        return nil
      }
      i &+= 2
    }
  }

  /// Whether `json` is the same configuration, with the elements of its arrays
  /// of strings in any order.
  func matches(_ json: UnsafeBufferPointer<UInt8>) -> Bool {
    return matchingCount(atStartOf: json) == json.count
  }

  /// If `input` starts with the same configuration, with the elements of its
  /// arrays of strings in any order, returns its number of bytes.
  func matchingCount(atStartOf input: UnsafeBufferPointer<UInt8>) -> Int? {
    // JSON usually has no whitespace, so everything but the arrays of strings
    // is the same bytes. Only look at its structure if that's not so.
    beginMatching()
    var segmentScanner = Scanner(matcher: self, input: input)
    if segmentScanner.segments() {
      if !escaped {
        segmentScanner.skipWhitespace()
      }
      return segmentScanner.index
    }

    beginMatching()
    var scanner = Scanner(matcher: self, input: input)
    guard scanner.value(depth: 0) else {
      return nil
    }
    if !escaped {
      scanner.skipWhitespace()
    }
    guard scanner.skeletonIndex == skeleton.count && scanner.stringArrayIndex == stringArrays.count else {
      return nil
    }
    return scanner.index
  }

  /// Forgets which elements were seen.
  private func beginMatching() {
    generation &+= 1
    if generation == 0 {
      // Wrapped around; forget all marks.
      for i in seen.indices { seen[i] = 0 }
      generation = 1
    }
  }

  /// Walks JSON like `BuildConfigurationKeyBuilder`, comparing what it would
  /// write to the skeleton, and looking the elements of arrays of strings up.
  private struct Scanner {
    let matcher: BuildConfigurationMatcher
    let input: UnsafeBufferPointer<UInt8>
    var index = 0
    var skeletonIndex = 0
    var stringArrayIndex = 0

    init(matcher: BuildConfigurationMatcher, input: UnsafeBufferPointer<UInt8>) {
      self.matcher = matcher
      self.input = input
    }

    mutating func skipWhitespace() {
      while index < input.count {
        switch input[index] {
        case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"):
          index += 1
        default:
          return
        }
      }
    }

    /// Consumes `byte` from the skeleton.
    mutating func expect(_ byte: UInt8) -> Bool {
      guard skeletonIndex < matcher.skeleton.count, matcher.skeleton[skeletonIndex] == byte else {
        return false
      }
      skeletonIndex += 1
      return true
    }

    /// Consumes `input[range]` from the skeleton.
    mutating func expect(_ range: Range<Int>) -> Bool {
      guard matcher.skeleton.count - skeletonIndex >= range.count else {
        return false
      }
      for i in range {
        if matcher.skeleton[skeletonIndex] != input[i] {
          return false
        }
        skeletonIndex += 1
      }
      return true
    }

    func stringEnd(from start: Int) -> Int? {
      return SwiftCompilerPluginMessageHandling.stringEnd(in: input, from: start, escaped: matcher.escaped)
    }

    /// Consumes the whole configuration if it has no whitespace outside of its
    /// arrays of strings.
    mutating func segments() -> Bool {
      return matcher.skeleton.withUnsafeBufferPointer { skeleton in
        for segment in matcher.segments {
          if segment.lowerBound != 0 {
            guard index < input.count, input[index] == UInt8(ascii: "["), stringArray() else {
              return false
            }
          }
          guard input.count - index >= segment.count,
            BuildConfigurationMatcher.equal(skeleton, segment, input, index..<(index + segment.count))
          else {
            return false
          }
          index += segment.count
        }
        return true
      }
    }

    mutating func value(depth: Int) -> Bool {
      guard depth < 8 else { return false }
      skipWhitespace()
      guard index < input.count else { return false }
      if isAtString(input, index, escaped: matcher.escaped) {
        guard let end = stringEnd(from: index), expect(index..<end) else { return false }
        index = end
        return true
      }
      switch input[index] {
      case UInt8(ascii: "{"):
        return object(depth: depth)
      case UInt8(ascii: "["):
        if skeletonIndex < matcher.skeleton.count,
          matcher.skeleton[skeletonIndex] == BuildConfigurationKeyBuilder.stringArrayPlaceholder
        {
          skeletonIndex += 1
          return stringArray()
        }
        return array(depth: depth)
      default:
        // A number, `true`, `false` or `null`.
        let start = index
        while index < input.count {
          let byte = input[index]
          if byte == UInt8(ascii: ",") || byte == UInt8(ascii: "]") || byte == UInt8(ascii: "}")
            || byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\t")
            || byte == UInt8(ascii: "\r")
          {
            break
          }
          guard byte != UInt8(ascii: "\""), byte != UInt8(ascii: "["), byte != UInt8(ascii: "{"),
            !matcher.escaped || byte != UInt8(ascii: "\\")
          else {
            return false
          }
          index += 1
        }
        return index > start && expect(start..<index)
      }
    }

    mutating func object(depth: Int) -> Bool {
      index += 1  // '{'
      guard expect(UInt8(ascii: "{")) else { return false }
      skipWhitespace()
      if index < input.count, input[index] == UInt8(ascii: "}") {
        index += 1
        return expect(UInt8(ascii: "}"))
      }
      while true {
        skipWhitespace()
        guard isAtString(input, index, escaped: matcher.escaped), let end = stringEnd(from: index),
          expect(index..<end)
        else {
          return false
        }
        index = end
        skipWhitespace()
        guard index < input.count, input[index] == UInt8(ascii: ":"), expect(UInt8(ascii: ":")) else { return false }
        index += 1
        guard value(depth: depth + 1) else { return false }
        skipWhitespace()
        guard index < input.count else { return false }
        if input[index] == UInt8(ascii: ",") {
          index += 1
          guard expect(UInt8(ascii: ",")) else { return false }
          continue
        }
        guard input[index] == UInt8(ascii: "}") else { return false }
        index += 1
        return expect(UInt8(ascii: "}"))
      }
    }

    /// An array that is copied in order.
    mutating func array(depth: Int) -> Bool {
      index += 1  // '['
      guard expect(UInt8(ascii: "[")) else { return false }
      skipWhitespace()
      if index < input.count, input[index] == UInt8(ascii: "]") {
        index += 1
        return expect(UInt8(ascii: "]"))
      }
      while true {
        guard value(depth: depth + 1) else { return false }
        skipWhitespace()
        guard index < input.count else { return false }
        if input[index] == UInt8(ascii: ",") {
          index += 1
          guard expect(UInt8(ascii: ",")) else { return false }
          continue
        }
        guard input[index] == UInt8(ascii: "]") else { return false }
        index += 1
        return expect(UInt8(ascii: "]"))
      }
    }

    /// An array of strings, which must have the same elements as the next
    /// array of strings of the matcher.
    mutating func stringArray() -> Bool {
      guard stringArrayIndex < matcher.stringArrays.count else { return false }
      let expected = matcher.stringArrays[stringArrayIndex]
      stringArrayIndex += 1
      let storage = UnsafeBufferPointer(matcher.storage)
      let table = expected.table
      let elements = expected.elements
      let seen = matcher.seen
      let mask = table.count - 1
      let generation = matcher.generation
      index += 1  // '['
      var count = 0
      while true {
        skipWhitespace()
        guard isAtString(input, index, escaped: matcher.escaped) else {
          return false
        }
        let start = index
        guard
          let (end, hash) = matcher.escaped
            ? BuildConfigurationMatcher.scanEscapedString(in: input, from: start)
            : BuildConfigurationMatcher.scanString(in: input, from: start)
        else {
          return false
        }
        let element = start..<end
        index = end
        var slot = hash & mask
        while true {
          let entry = Int(table[slot])
          guard entry != 0 else { return false }
          if BuildConfigurationMatcher.equal(storage, elements[entry &- 1], input, element) {
            let seenIndex = expected.seenOffset &+ entry &- 1
            guard seen[seenIndex] != generation else { return false }
            seen[seenIndex] = generation
            break
          }
          slot = (slot &+ 1) & mask
        }
        count += 1
        skipWhitespace()
        guard index < input.count else { return false }
        if input[index] == UInt8(ascii: ",") {
          index += 1
          continue
        }
        guard input[index] == UInt8(ascii: "]") else { return false }
        index += 1
        return count == expected.elements.count
      }
    }
  }
}
