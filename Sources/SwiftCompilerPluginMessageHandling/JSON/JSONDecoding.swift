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

internal import SwiftIfConfig

#if RESILIENT_LIBRARIES
@_implementationOnly private import _SwiftSyntaxCShims
#else
private import _SwiftSyntaxCShims
#endif

func decodeFromJSON<T: Decodable>(json: UnsafeBufferPointer<UInt8>) throws -> T {
  let map: JSONMap
  do {
    map = try JSONScanner.scan(buffer: json)
  } catch let err as JSONError {
    throw DecodingError.dataCorrupted(
      DecodingError.Context(
        codingPath: [],
        debugDescription: "Corrupted JSON",
        underlyingError: err
      )
    )
  }
  return try map.withValue { value in
    // Macro expansion requests and build configurations are decoded directly
    // from the JSON map, without the overhead of the generic `Decodable`
    // machinery. Anything unexpected is left to `Decodable`, which also
    // reports errors.
    if T.self == HostToPluginMessage.self, let message = HostToPluginMessage(fastJSON: value) {
      return message as! T
    }
    if T.self == StaticBuildConfiguration.self, let configuration = StaticBuildConfiguration(fastJSON: value) {
      return configuration as! T
    }
    let decoder = JSONDecoding(value: value, codingPathNode: .root)
    return try T.init(from: decoder)
  }
}

/*
 JSONMap is inspired by swift-foundation's JSONMap.

 For JSON payload such as:

 ```
 {"foo": [-1.3, true], "barz": 42}
 ```

 will be scanned by 'JSONScanner' into a map like:

 ```
 <OM> == Object Marker
 <AM> == Array Marker
 <SS> == Simple String (a variant of String that can has no escapes and can be passed directly to a UTF-8 parser)
 <NM> == Number Marker
 <TL> == NULL Marker
 map: [
   0: <OM>,      -- object marker
   1: 17,        |  `- number of *map* elements this object occupies
   2: <SS>,      | --- key 1: 'foo'
   3: <int_ptr>, | |   |- pointer in the payload
   4: 3,         | |   `- length
   5: <AM>,      | --- value 1: array
   6: 6,         | |   `- number of *map* elements this array occupies
   7: <NM>,      | | -- arr elm 1: '-1.3'
   8: <int_ptr>, | | |
   9: 4,         | | |
  10: <TL>,      | | -- arr elm 2: 'true'
  11: <SS>,      | --- key 2: 'barz'
  12: <int_ptr>, | |
  13: 4,         | |
  14: <NM>       | --- value 2: '42'
  15: <int_ptr>, | |
  16: 2,         | |
 ]
 ```
 To decode '<root>.barz' value:
 1. Index 0 indicates it's a object.
 2. Parse a key string at index 2, which is "foo", not a match for "barz"
 3. Skip the key and the value by advancing the index by 'mapSize' of them, 3 and 6.
 4. Parse a key string at index 11, matching "barz"
 5. Parse a value number at the pointer of index 15, length at index 16
*/

private struct JSONMap {
  enum Descriptor: Int {

    // MARK: - Keywords; mapSize:1 [desc]
    //   desc: Descriptor.rawValue

    /// 'null'
    case nullKeyword
    /// 'true' size:1
    case trueKeyword
    /// 'false' size:1
    case falseKeyword

    // MARK: - Scalar values; mapSize:3 [desc, pointer, length]
    //   desc: Descriptor.rawValue
    //   pointer: pointer to the start of the value in the source UTF-8 JSON buffer.
    //   length: the length of the value in the source UTF-8 JSON buffer.

    /// Integer and floating number.
    case number
    /// ASCII non-escaped string.
    case asciiSimpleString
    /// Non escaped string.
    case simpleString
    /// String with escape sequences.
    case string

    // MARK: - Collections; mapSize: 2 + variable [desc, size, element...]
    //   desc: Descriptor.rawValue
    //   size: the map size this collection occupies.
    //   element * n: JSON values in this collection. For collections, sequence of key/value pairs.

    /// Object '{ ... }'. Elements are (key, value)...
    case object
    /// Array '[ ... ]'.
    case array
  }
  let data: [Int]

  /// Top-level value.
  func withValue<T>(_ body: (JSONMapValue) throws -> T) rethrows -> T {
    try data.withUnsafeBufferPointer { buf in
      try body(JSONMapValue(data: buf.baseAddress!))
    }
  }
}

private struct JSONMapBuilder {
  var mapData: [Int]

  init() {
    mapData = []
    mapData.reserveCapacity(128)  // 128 is good enough for most PluginMessage.
  }

  /// Record .nullKeyword, .trueKeyword, or .falseKeyword.
  @inline(__always)
  mutating func record(_ descriptor: JSONMap.Descriptor) {
    mapData.append(descriptor.rawValue)
  }

  /// Record literal values i.e. numbers and strings, with a range in the source buffer.
  @inline(__always)
  mutating func record(_ descriptor: JSONMap.Descriptor, range: Range<UnsafePointer<UInt8>>) {
    mapData.append(descriptor.rawValue)
    mapData.append(Int(bitPattern: range.lowerBound))
    mapData.append(range.count)
  }

  /// Record starting of a collection i.e. .array or .object. Must be paired with
  /// closeCollection(handle:) call using the returned handle.
  @inline(__always)
  mutating func startCollection(_ descriptor: JSONMap.Descriptor) -> Int {
    let handle = mapData.count
    mapData.append(descriptor.rawValue)
    mapData.append(0)  // Count, this will be updated in closeCollection()
    return handle
  }

  /// Close the collection. Accepts a "handle" returned from startCollection(_:).
  @inline(__always)
  mutating func closeCollection(handle: Int) {
    // 'handle': descriptor index.
    // 'handle+1': counter index.
    mapData[handle + 1] = mapData.count - handle
  }

  func finalize() -> JSONMap {
    JSONMap(data: mapData)
  }
}

private enum JSONError: Error, CustomStringConvertible {
  case unexpectedEndOfFile
  case unexpectedCharacter(UInt8, context: String)
  case invalidUTF8

  var description: String {
    switch self {
    case .unexpectedEndOfFile:
      return "unexpected end of file"
    case .unexpectedCharacter(let c, let ctxt):
      let char = c < 0x80 ? String(UnicodeScalar(c)) : "0x" + String(c, radix: 16, uppercase: true)
      return "unexpected character '\(char)'; \(ctxt)"
    case .invalidUTF8:
      return "invalid UTF-8 sequence in string"
    }
  }
}

private struct JSONScanner {
  typealias Cursor = UnsafePointer<UInt8>

  let endPtr: Cursor
  var ptr: Cursor
  var map: JSONMapBuilder

  init(buffer: UnsafeBufferPointer<UInt8>) {
    self.ptr = buffer.baseAddress!
    self.endPtr = buffer.baseAddress! + buffer.count
    self.map = JSONMapBuilder()
  }

  var hasData: Bool {
    ptr != endPtr
  }

  @inline(__always)
  mutating func skipWhitespace() {
    while hasData {
      switch ptr.pointee {
      case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"):
        ptr += 1
      default:
        return
      }
    }
  }

  @inline(__always)
  mutating func advance() throws -> UInt8 {
    guard hasData else {
      throw JSONError.unexpectedEndOfFile
    }
    let value = ptr.pointee
    ptr += 1
    return value
  }

  @inline(__always)
  mutating func advance(if char: UnicodeScalar) -> Bool {
    guard hasData, ptr.pointee == UInt8(ascii: char) else {
      return false
    }
    ptr += 1
    return true
  }

  @inline(__always)
  mutating func advance(if range: ClosedRange<UnicodeScalar>) -> Bool {
    guard hasData, range.contains(UnicodeScalar(ptr.pointee)) else {
      return false
    }
    ptr += 1
    return true
  }

  @inline(__always)
  mutating func expect(ascii char: UnicodeScalar) throws {
    guard hasData else {
      throw JSONError.unexpectedEndOfFile
    }
    guard ptr.pointee == UInt8(ascii: char) else {
      throw JSONError.unexpectedCharacter(ptr.pointee, context: "expected '\(char)'")
    }
    ptr += 1
  }

  mutating func scanNull() throws {
    try expect(ascii: "u")
    try expect(ascii: "l")
    try expect(ascii: "l")
    map.record(.nullKeyword)
  }

  mutating func scanTrue() throws {
    try expect(ascii: "r")
    try expect(ascii: "u")
    try expect(ascii: "e")
    map.record(.trueKeyword)
  }

  mutating func scanFalse() throws {
    try expect(ascii: "a")
    try expect(ascii: "l")
    try expect(ascii: "s")
    try expect(ascii: "e")
    map.record(.falseKeyword)
  }

  mutating func scanString(start: Cursor, mayBeCached: Bool = false) throws {
    ptr = start
    try expect(ascii: "\"")

    // A long string with escapes that was seen in a previous message, like the
    // build configuration the compiler sends with every request, is recognized
    // without scanning it byte by byte.
    if mayBeCached, endPtr - ptr > JSONEscapedStringCache.minimumCount,
      let count = JSONEscapedStringCache.shared.matchingCount(at: ptr, end: endPtr)
    {
      ptr += count
      try expect(ascii: "\"")
      map.record(.string, range: (start + 1)..<(ptr - 1))
      return
    }

    var hasEscape = false
    var hasNonASCII = false
    var cursor = ptr
    var remaining = cursor.distance(to: endPtr)
    func advance(_ distance: Int) {
      cursor += distance
      remaining &-= distance
    }
    SCAN: while remaining != 0 {
      if remaining >= ByteWord.byteCount {
        // Skip ordinary ASCII a word at a time. Loads stay within the input,
        // and any non-ASCII byte falls back to the scalar scan below.
        let word = ByteWord.load(cursor)
        if _fastPath(ByteWord.nonASCIIMask(word) == 0) {
          let (count, stopped) = Self.scanASCIIWord(word, hasEscape: &hasEscape)
          advance(count)
          if !stopped {
            continue
          }
        }
      }

      switch cursor.pointee {
      case UInt8(ascii: "\""):
        break SCAN
      case UInt8(ascii: "\\"):
        hasEscape = true
        // Skip the backslash. Escape sequences are validated when
        // _JSONStringParser.decodeStringWithEscapes() decodes them, so skip the
        // next character too if it's printable ASCII. Otherwise the next
        // iteration validates it.
        advance(1)
        guard remaining != 0 else {
          throw JSONError.unexpectedEndOfFile
        }
        if Self.isPrintableASCII(cursor.pointee) {
          advance(1)
        }
        continue SCAN
      case ..<0x80:
        guard _fastPath(cursor.pointee >= 0x20) else {
          throw JSONError.unexpectedCharacter(cursor.pointee, context: "unescaped control character in string")
        }
        // Printable ASCII.
        advance(1)
        continue SCAN
      default:
        hasNonASCII = true
        repeat {
          advance(try Self.scanNonASCIIScalar(at: cursor, remaining: remaining))
        } while remaining != 0 && cursor.pointee >= 0x80
      }
    }
    ptr = cursor
    try expect(ascii: "\"")

    let kind: JSONMap.Descriptor
    if hasEscape {
      kind = .string
    } else if hasNonASCII {
      kind = .simpleString
    } else {
      kind = .asciiSimpleString
    }
    map.record(kind, range: (start + 1)..<(ptr - 1))
  }

  /// Scan the start of 'word', a word of ASCII string content, up to the first
  /// byte the scalar scan needs to look at: a closing quote, a control
  /// character, or an escaped backslash. Escape sequences are validated when
  /// they're decoded, so a word with escapes only needs to know which quotes
  /// are escaped.
  ///
  /// Returns the number of bytes scanned, and whether the scan stopped at a
  /// byte that needs the scalar scan. Sets 'hasEscape' if the scanned bytes
  /// contain an escape.
  @inline(__always)
  private static func scanASCIIWord(
    _ word: ByteWord.Word,
    hasEscape: inout Bool
  ) -> (count: Int, stopped: Bool) {
    let control = ByteWord.controlMask(word)
    let quote = ByteWord.mask(word, equalTo: UInt8(ascii: "\""))
    let backslash = ByteWord.mask(word, equalTo: UInt8(ascii: "\\"))
    if _fastPath(control | quote | backslash == 0) {
      return (ByteWord.byteCount, false)
    }

    let exactBackslash = ByteWord.exactMask(word, equalTo: UInt8(ascii: "\\"))
    guard exactBackslash & (exactBackslash << 8) == 0 else {
      // An escaped backslash. Stop at the first special byte, and let the
      // scalar scan handle the escape sequences.
      return (ByteWord.firstMarkedIndex(control | quote | backslash), true)
    }
    // No backslash is escaped, so each one escapes the byte after it.
    let unescapedQuote = ByteWord.exactMask(word, equalTo: UInt8(ascii: "\"")) & ~(exactBackslash << 8)
    let stop = unescapedQuote | control
    if stop == 0 {
      hasEscape = true
      // A backslash in the last byte escapes the first byte of the next word,
      // so leave it for the next word.
      let lastIsBackslash = exactBackslash >> (ByteWord.Word.bitWidth - 8) != 0
      return (lastIsBackslash ? ByteWord.byteCount - 1 : ByteWord.byteCount, false)
    }
    if exactBackslash & ByteWord.bitsBeforeFirstMarked(stop) != 0 {
      hasEscape = true
    }
    return (ByteWord.firstMarkedIndex(stop), true)
  }

  /// Validate the non-ASCII scalar at 'cursor', and return its length in
  /// bytes. Two ordinary three-byte scalars may be validated together,
  /// returning 6. The byte at 'cursor' must be non-ASCII, and 'remaining' is
  /// the number of bytes from 'cursor' to the end of the input.
  ///
  /// Strings are validated while they're scanned, which reads each byte once,
  /// and covers object keys and ignored fields that are never decoded.
  @inline(__always)
  private static func scanNonASCIIScalar(at cursor: Cursor, remaining: Int) throws -> Int {
    let first = cursor.pointee
    switch first {
    case ..<0xE0:
      // Two-byte scalar '110xxxxx 10xxxxxx'. This also rejects a stray
      // continuation byte (0x80...0xBF) and the overlong leads C0 and C1.
      guard first >= 0xC2, remaining >= 2, cursor[1] & 0xC0 == 0x80 else {
        throw JSONError.invalidUTF8
      }
      return 2
    case ..<0xF0:
      // Three-byte scalar '1110xxxx 10xxxxxx 10xxxxxx'.
      //
      // Validate two ordinary three-byte scalars together. E0 and ED need
      // stricter second-byte bounds and use the scalar checks below.
      if remaining >= MemoryLayout<UInt64>.size, first != 0xE0, first != 0xED {
        let pair = UInt64(littleEndian: UnsafeRawPointer(cursor).loadUnaligned(as: UInt64.self))
        let next = UInt8(truncatingIfNeeded: pair >> 24)
        let twoScalars = UTF8Pattern.threeByteScalar | UTF8Pattern.threeByteScalar << 24
        if twoScalars.matches(pair), next != 0xE0, next != 0xED {
          return 6
        }
      }
      guard remaining >= 3 else {
        throw JSONError.invalidUTF8
      }
      let continuation = UInt16(littleEndian: UnsafeRawPointer(cursor + 1).loadUnaligned(as: UInt16.self))
      let second = UInt8(truncatingIfNeeded: continuation)
      guard UTF8Pattern.continuation.repeated(2).matches(continuation),
        first != 0xE0 || second >= 0xA0,  // Exclude overlong encodings.
        first != 0xED || second < 0xA0  // Exclude UTF-16 surrogates.
      else {
        throw JSONError.invalidUTF8
      }
      return 3
    default:
      // Four-byte scalar '11110xxx 10xxxxxx 10xxxxxx 10xxxxxx'. Leads above F4
      // are invalid.
      guard first <= 0xF4, remaining >= 4 else {
        throw JSONError.invalidUTF8
      }
      let scalar = UInt32(littleEndian: UnsafeRawPointer(cursor).loadUnaligned(as: UInt32.self))
      let second = UInt8(truncatingIfNeeded: scalar >> 8)
      guard (UTF8Pattern.continuation.repeated(3) << 8).matches(scalar),
        first != 0xF0 || second >= 0x90,  // Exclude overlong encodings.
        first != 0xF4 || second < 0x90  // Exclude scalars above U+10FFFF.
      else {
        throw JSONError.invalidUTF8
      }
      return 4
    }
  }

  /// Whether 'byte' is ASCII in 0x20...0x7F, i.e. not a control character
  /// that JSON requires to be escaped in strings.
  @inline(__always)
  private static func isPrintableASCII(_ byte: UInt8) -> Bool {
    byte &- 0x20 < 0x60
  }

  mutating func scanNumber(start: Cursor) throws {
    // FIXME: Error for invalid literal e.g. 'e-', '.e+'
    ptr = start
    _ = advance(if: "-")
    while advance(if: "0"..."9") {}
    if advance(if: ".") {
      while advance(if: "0"..."9") {}
    }
    if advance(if: "e") || advance(if: "E") {
      _ = advance(if: "-") || advance(if: "+")
      while advance(if: "0"..."9") {}
    }
    map.record(.number, range: start..<ptr)
  }

  mutating func scanObject() throws {
    let handle = map.startCollection(.object)
    skipWhitespace()
    if !advance(if: "}") {
      while hasData {
        try scanString(start: ptr)
        skipWhitespace()
        try expect(ascii: ":")
        try scanValue()
        if advance(if: ",") {
          skipWhitespace()
          continue
        }
        break
      }
      try expect(ascii: "}")
    }
    map.closeCollection(handle: handle)
  }

  mutating func scanArray() throws {
    let handle = map.startCollection(.array)
    skipWhitespace()
    if !advance(if: "]") {
      while hasData {
        try scanValue()
        if advance(if: ",") {
          skipWhitespace()
          continue
        }
        break
      }
      try expect(ascii: "]")
    }
    map.closeCollection(handle: handle)
  }

  mutating func scanValue() throws {
    skipWhitespace()
    let start = ptr
    switch try advance() {
    case UInt8(ascii: "n"):
      try scanNull()
    case UInt8(ascii: "t"):
      try scanTrue()
    case UInt8(ascii: "f"):
      try scanFalse()
    case UInt8(ascii: "\""):
      try scanString(start: start, mayBeCached: true)
    case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
      try scanNumber(start: start)
    case UInt8(ascii: "{"):
      try scanObject()
    case UInt8(ascii: "["):
      try scanArray()
    case let chr:
      throw JSONError.unexpectedCharacter(chr, context: "value start")
    }
    skipWhitespace()
  }

  static func scan(buffer: UnsafeBufferPointer<UInt8>) throws -> JSONMap {
    JSONEscapedStringCache.shared.beginScan()
    var scanner = JSONScanner(buffer: buffer)
    try scanner.scanValue()
    if scanner.hasData {
      throw JSONError.unexpectedCharacter(scanner.ptr.pointee, context: "after top-level value")
    }

    return scanner.map.finalize()
  }
}

/// Represents a single value in a JSONMap.
private struct JSONMapValue {
  typealias Pointer = UnsafePointer<Int>
  /// Pointer to an element descriptor in the map.
  let data: Pointer

  @inline(__always)
  var endPtr: Pointer {
    data.advanced(by: mapSize)
  }

  /// The size of this value data in the map.
  @inline(__always)
  var mapSize: Int {
    switch JSONMap.Descriptor(rawValue: data[0]) {
    case .nullKeyword, .trueKeyword, .falseKeyword:
      return 1
    case .number, .asciiSimpleString, .simpleString, .string:
      return 3
    case .array, .object:
      return data[1]
    case nil:
      fatalError("invalid value descriptor")
    }
  }

  @inline(__always)
  func `is`(_ kind: JSONMap.Descriptor) -> Bool {
    return data[0] == kind.rawValue
  }
}

// MARK: Keyword primitives
extension JSONMapValue {
  @inline(__always)
  var isNull: Bool {
    return self.is(.nullKeyword)
  }

  @inline(__always)
  func asBool() -> Bool? {
    if self.is(.trueKeyword) {
      return true
    }
    if self.is(.falseKeyword) {
      return false
    }
    return nil
  }
}

// MARK: Scalar values

/// Remembers the last long JSON string with escape sequences that was decoded.
///
/// The compiler sends the same build configuration, a JSON document encoded as
/// a JSON string, with every macro expansion request. Remembering it lets the
/// scanner skip it with one comparison and the decoder return the same
/// `String` without unescaping it again. Newer compilers encode the sets in
/// the configuration in a different order every time, so the scanner also
/// recognizes the remembered configuration with its sets in another order, as
/// escaped in the request, and the decoder then returns the remembered
/// `String`, which is the same configuration. This stops remembering other
/// strings when they don't repeat.
private final class JSONEscapedStringCache: @unchecked Sendable {
  /// Strings shorter than this are not worth remembering.
  static let minimumCount = 1024

  static let shared = JSONEscapedStringCache()

  private let mutex = PlatformMutex.create()
  /// The source bytes, without the surrounding quotes, followed by a '"'.
  private var source: UnsafeMutableBufferPointer<UInt8>? = nil
  private var decoded: String = ""
  /// The last stored string that is a build configuration, which is
  /// remembered apart from `source`, since other long strings, like the source
  /// code of a macro expansion, come and go between configurations.
  private var configuration: (matcher: BuildConfigurationMatcher, decoded: String)? = nil
  /// The bytes the scanner of the current message recognized with the matcher
  /// of `configuration`, and the string the decoder returns for them.
  private var reorderedMatch: (start: UnsafePointer<UInt8>, count: Int, decoded: String)? = nil
  /// The number of strings stored since the last hit of `source`. Older
  /// compilers send the same build configuration every time, and newer ones
  /// in a different order, so this stops storing other strings once storing
  /// doesn't pay off.
  private var storesWithoutHit = 0
  private static let maximumStoresWithoutHit = 4

  private func withLock<R>(_ body: () -> R) -> R {
    mutex.lock()
    defer { mutex.unlock() }
    return body()
  }

  /// Called when the scanning of a message begins.
  func beginScan() {
    withLock {
      reorderedMatch = nil
    }
  }

  /// If the bytes at `start` are the remembered source followed by a '"',
  /// returns the number of bytes before that '"'. Also if they are the
  /// remembered build configuration with its sets in another order, which the
  /// decoder then returns the remembered `String` for.
  func matchingCount(at start: UnsafePointer<UInt8>, end: UnsafePointer<UInt8>) -> Int? {
    return withLock {
      // 'source' includes the closing quote.
      if let source, let base = source.baseAddress, end - start >= source.count,
        start.pointee == base.pointee, memcmp(start, base, source.count) == 0
      {
        storesWithoutHit = 0
        return source.count - 1
      }
      guard let configuration,
        let count = configuration.matcher.matchingCount(
          atStartOf: UnsafeBufferPointer(start: start, count: end - start)
        ),
        count < end - start, start[count] == UInt8(ascii: "\"")
      else {
        return nil
      }
      reorderedMatch = (start, count, configuration.decoded)
      return count
    }
  }

  func lookup(_ bytes: UnsafeBufferPointer<UInt8>) -> String? {
    return withLock {
      if let reorderedMatch, reorderedMatch.start == bytes.baseAddress, reorderedMatch.count == bytes.count {
        self.reorderedMatch = nil
        return reorderedMatch.decoded
      }
      guard let source, source.count - 1 == bytes.count,
        memcmp(bytes.baseAddress!, source.baseAddress!, bytes.count) == 0
      else {
        return nil
      }
      storesWithoutHit = 0
      return decoded
    }
  }

  func store(_ bytes: UnsafeBufferPointer<UInt8>, _ string: String) {
    // Only a JSON object can be a build configuration.
    if bytes.starts(with: [UInt8(ascii: "{"), UInt8(ascii: "\\"), UInt8(ascii: "\"")]),
      let matcher = BuildConfigurationMatcher(json: bytes, escaped: true)
    {
      withLock {
        configuration = (matcher, string)
      }
    }
    let isWorthStoring = withLock {
      guard storesWithoutHit < Self.maximumStoresWithoutHit else {
        return false
      }
      storesWithoutHit += 1
      if storesWithoutHit == Self.maximumStoresWithoutHit {
        // Forget the last string too, so that looking it up is free.
        source?.deallocate()
        source = nil
        decoded = ""
        return false
      }
      return true
    }
    guard isWorthStoring else {
      return
    }
    let copy = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: bytes.count + 1)
    _ = copy.initialize(from: bytes)
    copy[bytes.count] = UInt8(ascii: "\"")
    withLock {
      source?.deallocate()
      source = copy
      decoded = string
    }
  }
}

private enum _JSONStringParser {
  /// Decode a non-escaped string value from the buffer.
  @inline(__always)
  static func decodeSimpleString(source: UnsafeBufferPointer<UInt8>) -> String {
    if source.count <= 0 {
      return ""
    }
    return _makeString(unsafeUninitializedCapacity: source.count) { buffer in
      buffer.initialize(fromContentsOf: source)
    }
  }

  /// Decode a string value that includes escape sequences.
  static func decodeStringWithEscapes(source: UnsafeBufferPointer<UInt8>) -> String? {
    // JSON string with escape sequences must be 2 bytes or longer.
    assert(!source.isEmpty)

    let cache = JSONEscapedStringCache.shared
    guard source.count >= JSONEscapedStringCache.minimumCount else {
      return decodeStringWithEscapesUncached(source: source)
    }
    if let cached = cache.lookup(source) {
      return cached
    }
    let decoded = decodeStringWithEscapesUncached(source: source)
    if let decoded {
      cache.store(source, decoded)
    }
    return decoded
  }

  private static func decodeStringWithEscapesUncached(source: UnsafeBufferPointer<UInt8>) -> String? {

    // Decode 'source' UTF-8 JSON string literal into the uninitialized
    // UTF-8 buffer. Upon error, return 0 and make an empty string.
    let decoded = _makeString(unsafeUninitializedCapacity: source.count) { buffer in

      var cursor = source.baseAddress!
      let end = cursor + source.count
      var dest = buffer.baseAddress!

      while true {
        // Copy the non-escaped characters up to the next escape sequence.
        copyUntilBackslash(cursor: &cursor, end: end, dest: &dest)
        if cursor == end {
          break
        }

        // Decode the common single-character escape sequences, e.g. quotes in
        // the build configuration and newlines in source code, without a call.
        if cursor.distance(to: end) >= 2 {
          let decodedByte: UInt8?
          switch cursor[1] {
          case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): decodedByte = cursor[1]
          case UInt8(ascii: "n"): decodedByte = 0x0A
          case UInt8(ascii: "t"): decodedByte = 0x09
          case UInt8(ascii: "r"): decodedByte = 0x0D
          default: decodedByte = nil
          }
          if let decodedByte {
            dest.initialize(to: decodedByte)
            dest += 1
            cursor += 2
            continue
          }
        }

        guard let count = decodeEscapeSequence(cursor: &cursor, end: end, into: dest) else { return 0 }
        dest += count
      }

      return buffer.baseAddress!.distance(to: dest)
    }

    // If any error is detected, empty string is created.
    return decoded.isEmpty ? nil : decoded
  }

  /// Copy bytes from 'cursor' to 'dest' up to the first backslash or 'end',
  /// and advance both by the number of bytes copied. 'dest' must have room for
  /// all bytes in 'cursor..<end'.
  @inline(__always)
  private static func copyUntilBackslash(
    cursor: inout UnsafePointer<UInt8>,
    end: UnsafePointer<UInt8>,
    dest: inout UnsafeMutablePointer<UInt8>
  ) {
    while cursor.distance(to: end) >= ByteWord.byteCount {
      // Store the whole word even if it contains a backslash. The bytes from
      // the backslash on are overwritten by the rest of the decoding.
      let word = ByteWord.load(cursor)
      ByteWord.store(word, to: dest)
      let backslash = ByteWord.mask(word, equalTo: UInt8(ascii: "\\"))
      if backslash != 0 {
        let count = ByteWord.firstMarkedIndex(backslash)
        cursor += count
        dest += count
        return
      }
      cursor += ByteWord.byteCount
      dest += ByteWord.byteCount
    }
    while cursor != end && cursor.pointee != UInt8(ascii: "\\") {
      dest.initialize(to: cursor.pointee)
      cursor += 1
      dest += 1
    }
  }

  /// Decode a JSON escape sequence, advance 'cursor' to end of the escape
  /// sequence, and write the decoded bytes to 'destination'.
  /// Returns the number of bytes written, or 'nil' on error.
  ///
  ///  - Note: We don't report detailed errors for now because we only care
  ///          well-formed payloads from the compiler.
  private static func decodeEscapeSequence(
    cursor: inout UnsafePointer<UInt8>,
    end: UnsafePointer<UInt8>,
    into destination: UnsafeMutablePointer<UInt8>
  ) -> Int? {
    assert(cursor.pointee == UInt8(ascii: "\\"))
    guard cursor.distance(to: end) >= 2 else { return nil }

    // Eat backslash and the next character.
    cursor += 2
    let byte: UInt8
    switch cursor[-1] {
    case UInt8(ascii: "\""): byte = UInt8(ascii: "\"")
    case UInt8(ascii: "'"): byte = UInt8(ascii: "'")
    case UInt8(ascii: "\\"): byte = UInt8(ascii: "\\")
    case UInt8(ascii: "/"): byte = UInt8(ascii: "/")
    case UInt8(ascii: "b"): byte = 0x08
    case UInt8(ascii: "f"): byte = 0x0C
    case UInt8(ascii: "n"): byte = 0x0A
    case UInt8(ascii: "r"): byte = 0x0D
    case UInt8(ascii: "t"): byte = 0x09
    case UInt8(ascii: "u"):
      guard cursor.distance(to: end) >= 4 else { return nil }

      // Parse 4 hex digits into a UTF-16 code unit.
      let result: UInt16? = _JSONNumberParser.parseHexIntegerDigits(
        source: UnsafeBufferPointer(start: cursor, count: 4)
      )
      guard let result else { return nil }
      cursor += 4

      // Transcode UTF-16 code units to UTF-8.
      var count = 0
      let hadError: Bool
      if UTF16.isLeadSurrogate(result) {
        // Expect a trail surrogate.
        guard cursor.distance(to: end) >= 6,
          cursor[0] == UInt8(ascii: "\\"),
          cursor[1] == UInt8(ascii: "u")
        else { return nil }

        let trail: UInt16? = _JSONNumberParser.parseHexIntegerDigits(
          source: UnsafeBufferPointer(start: cursor + 2, count: 4)
        )
        guard let trail, UTF16.isTrailSurrogate(trail) else { return nil }
        cursor += 6

        hadError = transcode(
          [result, trail].makeIterator(),
          from: UTF16.self,
          to: UTF8.self,
          stoppingOnError: true,
          into: {
            destination.advanced(by: count).initialize(to: $0)
            count += 1
          }
        )
      } else if UTF16.isTrailSurrogate(result) {
        return nil
      } else {
        hadError = transcode(
          CollectionOfOne(result).makeIterator(),
          from: UTF16.self,
          to: UTF8.self,
          stoppingOnError: true,
          into: {
            destination.advanced(by: count).initialize(to: $0)
            count += 1
          }
        )
      }
      guard !hadError else { return nil }
      return count
    default:
      // invalid escape sequence.
      return nil
    }
    destination.initialize(to: byte)
    return 1
  }

  /// SwiftStdlib 5.3 compatibility shim for
  /// 'String.init(unsafeUninitializedCapacity:initializingUTF8With:)'
  private static func _makeString(
    unsafeUninitializedCapacity capacity: Int,
    initializingUTF8With initializer: (UnsafeMutableBufferPointer<UInt8>) throws -> Int
  ) rethrows -> String {
    if #available(macOS 11.0, iOS 14.0, watchOS 7.0, tvOS 14.0, *) {
      return try String(unsafeUninitializedCapacity: capacity, initializingUTF8With: initializer)
    } else {
      let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: capacity)
      let count = try initializer(buffer)
      return String(decoding: buffer[..<count], as: UTF8.self)
    }
  }
}

private enum _JSONNumberParser {
  static func parseInteger<Integer: FixedWidthInteger>(source: UnsafeBufferPointer<UInt8>) -> Integer? {
    var source = source[...]
    let isNegative = source.first == UInt8(ascii: "-")
    if isNegative {
      source = source.dropFirst()
    }
    var value: Integer = 0
    var overflowed: Bool = false
    while let digit = source.popFirst() {
      let digitValue = Integer(truncatingIfNeeded: digit &- UInt8(ascii: "0"))
      guard (0...9).contains(digitValue) else {
        return nil
      }
      (value, overflowed) = value.multipliedReportingOverflow(by: 10)
      guard !overflowed else {
        return nil
      }
      (value, overflowed) =
        isNegative
        ? value.subtractingReportingOverflow(digitValue)
        : value.addingReportingOverflow(digitValue)
      guard !overflowed else {
        return nil
      }
    }
    return value
  }

  static func parseFloatingPoint<Floating: BinaryFloatingPoint>(source: UnsafeBufferPointer<UInt8>) -> Floating? {
    // Since source is not NUL terminated, we need to make a temporary storage.
    // Depending on the length of the source, prepare the buffer on stack or heap,
    // then call 'impl(_:)' (defined below) for the actual operation.
    if source.count + 1 <= MemoryLayout<UInt64>.size {
      var stash: UInt64 = 0
      return withUnsafeMutableBytes(of: &stash) {
        $0.withMemoryRebound(to: UInt8.self, impl)
      }
    } else {
      let stash = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: source.count + 1)
      defer { stash.deallocate() }
      return impl(stash)
    }

    func impl(_ stash: UnsafeMutableBufferPointer<UInt8>) -> Floating? {
      // Create a NUL terminated string in the stash.
      assert(stash.count >= source.count + 1)
      let end = stash.initialize(fromContentsOf: source)
      stash.initializeElement(at: end, to: 0)

      var endPtr: UnsafeMutablePointer<CChar>? = nil
      let value: Floating?
      if Floating.self == Double.self {
        value = Floating(exactly: strtod(stash.baseAddress!, &endPtr))
      } else if Floating.self == Float.self {
        value = Floating(exactly: strtof(stash.baseAddress!, &endPtr))
      } else {
        preconditionFailure("unsupported floating point type")
      }
      guard let endPtr, endPtr == stash.baseAddress! + source.count else {
        return nil
      }
      return value
    }
  }

  static func parseHexIntegerDigits<Integer: FixedWidthInteger>(source: UnsafeBufferPointer<UInt8>) -> Integer? {
    var source = source[...]
    var value: Integer = 0
    var overflowed: Bool = false
    while let digit = source.popFirst() {
      let digitValue: Integer
      switch digit {
      case UInt8(ascii: "0")...UInt8(ascii: "9"):
        digitValue = Integer(truncatingIfNeeded: digit &- UInt8(ascii: "0"))
      case UInt8(ascii: "a")...UInt8(ascii: "f"):
        digitValue = Integer(truncatingIfNeeded: digit &- UInt8(ascii: "a") &+ 10)
      case UInt8(ascii: "A")...UInt8(ascii: "F"):
        digitValue = Integer(truncatingIfNeeded: digit &- UInt8(ascii: "A") &+ 10)
      default:
        return nil
      }
      (value, overflowed) = value.multipliedReportingOverflow(by: 16)
      guard !overflowed else {
        return nil
      }
      (value, overflowed) = value.addingReportingOverflow(digitValue)
      guard !overflowed else {
        return nil
      }
    }
    return value
  }
}

extension JSONMapValue {
  /// Get value buffer for .number, .string, and .simpleString.
  @inline(__always)
  func valueBuffer() -> UnsafeBufferPointer<UInt8> {
    UnsafeBufferPointer<UInt8>(
      start: UnsafePointer(bitPattern: data[1]),
      count: data[2]
    )
  }

  @inline(__always)
  func asString() -> String? {
    if self.is(.asciiSimpleString) || self.is(.simpleString) {
      return _JSONStringParser.decodeSimpleString(source: valueBuffer())
    }
    if self.is(.string) {
      return _JSONStringParser.decodeStringWithEscapes(source: valueBuffer())
    }
    return nil
  }

  /// Returns true if this value represents a string and equals to 'str'.
  ///
  /// This is faster than 'value.asString() == str' because this doesn't
  /// instantiate 'Swift.String' unless there are escaped characters or
  /// non-ASCII characters.
  func equals(to str: String) -> Bool {
    if self.is(.asciiSimpleString) {
      let lhs = valueBuffer()
      // Most keys differ in length; `utf8.count` doesn't need to look at the
      // bytes of a native string.
      if lhs.count != str.utf8.count {
        return false
      }
      var str = str
      return str.withUTF8 { rhs in
        if lhs.count != rhs.count {
          return false
        }
        guard let lBase = lhs.baseAddress, let rBase = rhs.baseAddress else {
          // If either `baseAddress` is `nil`, both are empty so returns `true`.
          return true
        }
        return memcmp(lBase, rBase, lhs.count) == 0
      }
    }
    return self.asString() == str
  }

  /// Same as `equals(to:)`, for a constant, which doesn't need to be made a
  /// 'Swift.String'.
  @inline(__always)
  func equals(toConstant str: StaticString) -> Bool {
    if self.is(.asciiSimpleString) {
      let count = data[2]
      return count == str.utf8CodeUnitCount && memcmp(valueBuffer().baseAddress!, str.utf8Start, count) == 0
    }
    return self.equals(to: str.description)
  }

  @inline(__always)
  func asFloatingPoint<Floating: BinaryFloatingPoint>(_: Floating.Type) -> Floating? {
    return _JSONNumberParser.parseFloatingPoint(source: self.valueBuffer())
  }

  @inline(__always)
  func asInteger<Integer: FixedWidthInteger>(_: Integer.Type) -> Integer? {
    // FIXME: Support 42.0 as an integer.
    return _JSONNumberParser.parseInteger(source: self.valueBuffer())
  }
}

// MARK: Collection values
extension JSONMapValue {
  struct JSONArray: Collection {
    let map: JSONMapValue

    var startIndex: Pointer { map.data.advanced(by: 2) }
    var endIndex: Pointer { map.endPtr }
    func index(after pointer: Pointer) -> Pointer {
      self[pointer].endPtr
    }
    subscript(pointer: Pointer) -> JSONMapValue {
      JSONMapValue(data: pointer)
    }
  }

  @inline(__always)
  func asArray() -> JSONArray? {
    guard self.is(.array) else {
      return nil
    }
    return JSONArray(map: self)
  }

  struct JSONObject {
    let map: JSONMapValue

    struct Iterator: IteratorProtocol {
      var currPtr: Pointer
      let endPtr: Pointer

      @inline(__always)
      init(map: JSONMapValue) {
        self.currPtr = map.data.advanced(by: 2)
        self.endPtr = map.endPtr
      }

      mutating func next() -> (key: JSONMapValue, value: JSONMapValue)? {
        guard currPtr != endPtr else {
          return nil
        }
        let key = JSONMapValue(data: currPtr)
        let val = JSONMapValue(data: key.endPtr)
        currPtr = val.endPtr
        return (key, val)
      }
    }

    @inline(__always)
    func makeIterator() -> Iterator {
      return Iterator(map: map)
    }

    @inline(__always)
    func find(_ key: String) -> JSONMapValue? {
      // Linear search because, unless there are many keys, creating dictionary
      // costs more for preparation. I.e. key string allocation and  dictionary
      // construction.
      var iter = makeIterator()
      while let elem = iter.next() {
        if elem.key.equals(to: key) {
          return elem.value
        }
      }
      return nil
    }

    /// Same as `find(_:)`, for a constant key.
    func find(constant key: StaticString) -> JSONMapValue? {
      var iter = makeIterator()
      while let elem = iter.next() {
        if elem.key.equals(toConstant: key) {
          return elem.value
        }
      }
      return nil
    }

    @inline(__always)
    func contains(key: String) -> Bool {
      return find(key) != nil
    }
  }

  @inline(__always)
  func asObject() -> JSONObject? {
    guard self.is(.object) else {
      return nil
    }
    return JSONObject(map: self)
  }
}

private struct JSONDecoding {
  var value: JSONMapValue
  var codingPathNode: _CodingPathNode
}

// MARK: Pure decoding functions.
extension JSONDecoding {
  @inline(__always)
  private static func _checkNotNull<T>(
    _ value: JSONMapValue,
    expectedType: T.Type,
    for codingPathNode: _CodingPathNode,
    _ additionalKey: (any CodingKey)?
  ) throws {
    guard !value.isNull else {
      throw DecodingError.valueNotFound(
        expectedType,
        DecodingError.Context(
          codingPath: codingPathNode.path(byAppending: additionalKey),
          debugDescription: "Cannot get value of type \(expectedType) -- found null value instead"
        )
      )
    }
  }

  @inline(__always)
  static func _unwrapOrThrow<T>(
    _ result: T?,
    decoding value: JSONMapValue,
    codingPathNode: _CodingPathNode,
    _ additionalKey: (any CodingKey)?
  ) throws -> T {
    if let result = result {
      return result
    }
    try _checkNotNull(value, expectedType: T.self, for: codingPathNode, additionalKey)
    throw DecodingError.typeMismatch(
      T.self,
      .init(
        codingPath: codingPathNode.path(byAppending: additionalKey),
        debugDescription: "type mismatch"
      )
    )
  }

  @inline(__always)
  static func _decode(
    _ value: JSONMapValue,
    as _: Bool.Type,
    codingPathNode: _CodingPathNode,
    _ additionalKey: (any CodingKey)?
  ) throws -> Bool {
    try _unwrapOrThrow(value.asBool(), decoding: value, codingPathNode: codingPathNode, additionalKey)
  }

  @inline(__always)
  static func _decode(
    _ value: JSONMapValue,
    as _: String.Type,
    codingPathNode: _CodingPathNode,
    _ additionalKey: (any CodingKey)?
  ) throws -> String {
    try _unwrapOrThrow(value.asString(), decoding: value, codingPathNode: codingPathNode, additionalKey)
  }

  @inline(__always)
  static func _decode<Integer: FixedWidthInteger>(
    _ value: JSONMapValue,
    as type: Integer.Type,
    codingPathNode: _CodingPathNode,
    _ additionalKey: (any CodingKey)?
  ) throws -> Integer {
    try _unwrapOrThrow(value.asInteger(type), decoding: value, codingPathNode: codingPathNode, additionalKey)
  }

  @inline(__always)
  static func _decode<Floating: BinaryFloatingPoint>(
    _ value: JSONMapValue,
    as type: Floating.Type,
    codingPathNode: _CodingPathNode,
    _ additionalKey: (any CodingKey)?
  ) throws -> Floating {
    try _unwrapOrThrow(value.asFloatingPoint(type), decoding: value, codingPathNode: codingPathNode, additionalKey)
  }

  static func _decodeGeneric<T: Decodable>(
    _ value: JSONMapValue,
    as type: T.Type,
    codingPathNode: _CodingPathNode,
    _ additionalKey: (any CodingKey)?
  ) throws -> T {
    let decoder = Self(value: value, codingPathNode: codingPathNode.appending(additionalKey))
    return try T.init(from: decoder)
  }
}

extension JSONDecoding: Decoder {
  var codingPath: [any CodingKey] {
    codingPathNode.path
  }
  var userInfo: [CodingUserInfoKey: Any] { [:] }

  fileprivate struct KeyedContainer<Key: CodingKey> {
    var codingPathNode: _CodingPathNode
    var mapping: JSONMapValue.JSONObject
  }

  fileprivate struct UnkeyedContainer {
    var codingPathNode: _CodingPathNode
    var currentIndex: Int
    var array: JSONMapValue.JSONArray
    var _currMapIdx: JSONMapValue.JSONArray.Index
  }

  func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
    return try KeyedDecodingContainer(
      KeyedContainer<Key>(
        value: value,
        codingPathNode: codingPathNode
      )
    )
  }

  func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
    return try UnkeyedContainer(
      value: value,
      codingPathNode: codingPathNode
    )
  }

  func singleValueContainer() throws -> any SingleValueDecodingContainer {
    return self
  }
}

extension JSONDecoding: SingleValueDecodingContainer {
  func decodeNil() -> Bool {
    value.isNull
  }

  func decode(_ type: Bool.Type) throws -> Bool {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode(_ type: String.Type) throws -> String {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode(_ type: Double.Type) throws -> Double {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode(_ type: Float.Type) throws -> Float {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode(_ type: Int.Type) throws -> Int {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode(_ type: Int8.Type) throws -> Int8 {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode(_ type: Int16.Type) throws -> Int16 {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode(_ type: Int32.Type) throws -> Int32 {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode(_ type: Int64.Type) throws -> Int64 {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode(_ type: UInt.Type) throws -> UInt {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode(_ type: UInt8.Type) throws -> UInt8 {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode(_ type: UInt16.Type) throws -> UInt16 {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode(_ type: UInt32.Type) throws -> UInt32 {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode(_ type: UInt64.Type) throws -> UInt64 {
    try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }

  func decode<T>(_ type: T.Type) throws -> T where T: Decodable {
    try JSONDecoding._decodeGeneric(value, as: type, codingPathNode: codingPathNode, _CodingKey?.none)
  }
}

extension JSONDecoding.KeyedContainer: KeyedDecodingContainerProtocol {
  var codingPath: [any CodingKey] {
    codingPathNode.path
  }

  var allKeys: [Key] {
    var iter = mapping.makeIterator()
    var keys: [Key] = []
    while let elem = iter.next() {
      if let key = Key(stringValue: elem.key.asString()!) {
        keys.append(key)
      }
    }
    return keys
  }

  func contains(_ key: Key) -> Bool {
    return mapping.contains(key: key.stringValue)
  }

  @inline(__always)
  func _getOrThrow(forKey key: Key) throws -> JSONMapValue {
    if let value = mapping.find(key.stringValue) {
      return value
    }
    throw DecodingError.keyNotFound(
      key,
      .init(
        codingPath: codingPathNode.path,
        debugDescription: "No value associated with key \(key) (\"\(key.stringValue)\")."
      )
    )
  }

  func decodeNil(forKey key: Key) throws -> Bool {
    try _getOrThrow(forKey: key).isNull
  }

  func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode(_ type: String.Type, forKey key: Key) throws -> String {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode(_ type: Double.Type, forKey key: Key) throws -> Double {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode(_ type: Float.Type, forKey key: Key) throws -> Float {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode(_ type: Int.Type, forKey key: Key) throws -> Int {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 {
    try JSONDecoding._decode(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
    try JSONDecoding._decodeGeneric(_getOrThrow(forKey: key), as: type, codingPathNode: codingPathNode, key)
  }

  func nestedContainer<NestedKey: CodingKey>(
    keyedBy keyType: NestedKey.Type,
    forKey key: Key
  ) throws -> KeyedDecodingContainer<NestedKey> {
    return try KeyedDecodingContainer(
      JSONDecoding.KeyedContainer<NestedKey>(
        value: try _getOrThrow(forKey: key),
        codingPathNode: codingPathNode.appending(key)
      )
    )
  }

  func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
    return try JSONDecoding.UnkeyedContainer(
      value: _getOrThrow(forKey: key),
      codingPathNode: codingPathNode.appending(key)
    )
  }

  func superDecoder() throws -> any Decoder {
    fatalError("unimplemented")
  }

  func superDecoder(forKey key: Key) throws -> any Decoder {
    fatalError("unimplemented")
  }

  init(value: JSONMapValue, codingPathNode: _CodingPathNode) throws {
    guard let mapping = value.asObject() else {
      throw DecodingError.typeMismatch(
        [String: Any].self,
        .init(
          codingPath: codingPathNode.path,
          debugDescription: "not an object"
        )
      )
    }
    self.codingPathNode = codingPathNode
    self.mapping = mapping
  }
}

extension JSONDecoding.UnkeyedContainer: UnkeyedDecodingContainer {
  var codingPath: [any CodingKey] {
    codingPathNode.path
  }

  var count: Int? {
    array.count
  }

  var isAtEnd: Bool {
    _currMapIdx == array.endIndex
  }

  @inline(__always)
  mutating func advanceToNextValue() {
    _currMapIdx = array.index(after: _currMapIdx)
    currentIndex += 1
  }

  @inline(__always)
  mutating func _getOrThrow() throws -> (index: _CodingKey, value: JSONMapValue) {
    let idx = currentIndex
    guard !isAtEnd else {
      throw DecodingError.valueNotFound(
        Any.self,
        .init(
          codingPath: codingPathNode.path(byAppendingIndex: idx),
          debugDescription: "Unkeyed container is at end"
        )
      )
    }
    let value = array[_currMapIdx]
    advanceToNextValue()
    return (_CodingKey(index: idx), value)
  }

  @inline(__always)
  mutating func _decodeInteger<Integer: FixedWidthInteger>(_ type: Integer.Type) throws -> Integer {
    let (idx, value) = try _getOrThrow()
    return try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, idx)
  }

  @inline(__always)
  mutating func _decodeFloating<Floating: BinaryFloatingPoint>(_ type: Floating.Type) throws -> Floating {
    let (idx, value) = try _getOrThrow()
    return try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, idx)
  }

  mutating func decodeNil() throws -> Bool {
    if !isAtEnd && array[_currMapIdx].isNull {
      advanceToNextValue()
      return true
    }
    // The protocol states:
    //   If the value is not null, does not increment currentIndex.
    return false
  }

  mutating func decode(_ type: Bool.Type) throws -> Bool {
    let (idx, value) = try _getOrThrow()
    return try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, idx)
  }

  mutating func decode(_ type: String.Type) throws -> String {
    let (idx, value) = try _getOrThrow()
    return try JSONDecoding._decode(value, as: type, codingPathNode: codingPathNode, idx)
  }

  mutating func decode(_ type: Double.Type) throws -> Double {
    try _decodeFloating(type)
  }

  mutating func decode(_ type: Float.Type) throws -> Float {
    try _decodeFloating(type)
  }

  mutating func decode(_ type: Int.Type) throws -> Int {
    try _decodeInteger(type)
  }

  mutating func decode(_ type: Int8.Type) throws -> Int8 {
    try _decodeInteger(type)
  }

  mutating func decode(_ type: Int16.Type) throws -> Int16 {
    try _decodeInteger(type)
  }

  mutating func decode(_ type: Int32.Type) throws -> Int32 {
    try _decodeInteger(type)
  }

  mutating func decode(_ type: Int64.Type) throws -> Int64 {
    try _decodeInteger(type)
  }

  mutating func decode(_ type: UInt.Type) throws -> UInt {
    try _decodeInteger(type)
  }

  mutating func decode(_ type: UInt8.Type) throws -> UInt8 {
    try _decodeInteger(type)
  }

  mutating func decode(_ type: UInt16.Type) throws -> UInt16 {
    try _decodeInteger(type)
  }

  mutating func decode(_ type: UInt32.Type) throws -> UInt32 {
    try _decodeInteger(type)
  }

  mutating func decode(_ type: UInt64.Type) throws -> UInt64 {
    try _decodeInteger(type)
  }

  mutating func decode<T>(_ type: T.Type) throws -> T where T: Decodable {
    let (idx, value) = try _getOrThrow()
    return try JSONDecoding._decodeGeneric(value, as: type, codingPathNode: codingPathNode, idx)
  }

  mutating func nestedContainer<NestedKey: CodingKey>(
    keyedBy keyType: NestedKey.Type
  ) throws -> KeyedDecodingContainer<NestedKey> {
    let (idx, value) = try _getOrThrow()
    return try KeyedDecodingContainer(
      JSONDecoding.KeyedContainer<NestedKey>(
        value: value,
        codingPathNode: codingPathNode.appending(idx)
      )
    )
  }

  mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
    let (idx, value) = try _getOrThrow()
    return try JSONDecoding.UnkeyedContainer(
      value: value,
      codingPathNode: codingPathNode.appending(idx)
    )
  }

  mutating func superDecoder() throws -> any Decoder {
    fatalError("unimplemented")
  }

  init(value: JSONMapValue, codingPathNode: _CodingPathNode) throws {
    guard let array = value.asArray() else {
      throw DecodingError.typeMismatch(
        [Any].self,
        .init(
          codingPath: codingPathNode.path,
          debugDescription: "not an array"
        )
      )
    }
    self.codingPathNode = codingPathNode
    self.currentIndex = 0
    self.array = array
    self._currMapIdx = array.startIndex
  }
}

/// Bytes packed in a machine word in little-endian order, so they can be
/// checked together. A "mask" has the high bit set in each byte that matches.
private enum ByteWord {
  typealias Word = UInt

  static let byteCount = MemoryLayout<Word>.size

  @inline(__always)
  static func load(_ ptr: UnsafePointer<UInt8>) -> Word {
    Word(littleEndian: UnsafeRawPointer(ptr).loadUnaligned(as: Word.self))
  }

  /// Store 'word' loaded by 'load(_:)' to 'ptr'.
  @inline(__always)
  static func store(_ word: Word, to ptr: UnsafeMutablePointer<UInt8>) {
    UnsafeMutableRawPointer(ptr).storeBytes(of: word.littleEndian, as: Word.self)
  }

  /// A word with every byte set to 'byte'.
  @inline(__always)
  static func repeating(_ byte: UInt8) -> Word {
    // 'Word.max / 0xFF' has 0x01 in every byte.
    Word(byte) &* (Word.max / 0xFF)
  }

  /// Bytes that are zero. The subtraction may also mark bytes after a zero
  /// byte, so only the first marked byte is exact.
  @inline(__always)
  static func zeroMask(_ word: Word) -> Word {
    (word &- repeating(0x01)) & ~word & repeating(0x80)
  }

  /// Bytes that are zero. Unlike 'zeroMask(_:)', every marked byte is exact.
  @inline(__always)
  static func exactZeroMask(_ word: Word) -> Word {
    let low7 = repeating(0x7F)
    return ~(((word & low7) &+ low7) | word) & repeating(0x80)
  }

  /// Bytes equal to 'byte'. Every marked byte is exact.
  @inline(__always)
  static func exactMask(_ word: Word, equalTo byte: UInt8) -> Word {
    exactZeroMask(word ^ repeating(byte))
  }

  /// All bits of the bytes before the first marked byte in 'mask', or all
  /// bits if none is marked.
  @inline(__always)
  static func bitsBeforeFirstMarked(_ mask: Word) -> Word {
    (mask & (0 &- mask)) &- 1
  }

  /// Bytes that are not ASCII (>= 0x80).
  @inline(__always)
  static func nonASCIIMask(_ word: Word) -> Word {
    word & repeating(0x80)
  }

  /// Bytes that are control characters (< 0x20), i.e. the top 3 bits are zero.
  @inline(__always)
  static func controlMask(_ word: Word) -> Word {
    zeroMask(word & repeating(0b1110_0000))
  }

  /// Bytes equal to 'byte'.
  @inline(__always)
  static func mask(_ word: Word, equalTo byte: UInt8) -> Word {
    zeroMask(word ^ repeating(byte))
  }

  /// Index of the first marked byte in 'mask', or 'byteCount' if none.
  @inline(__always)
  static func firstMarkedIndex(_ mask: Word) -> Int {
    mask.trailingZeroBitCount / 8
  }
}

/// Bit patterns of UTF-8 code units, packed in little-endian order. A value
/// matches if 'value & mask == bits'.
private struct UTF8Pattern {
  var mask: UInt64
  var bits: UInt64

  /// '10xxxxxx'
  static let continuation = UTF8Pattern(mask: 0b1100_0000, bits: 0b1000_0000)
  /// '1110xxxx'
  static let threeByteLead = UTF8Pattern(mask: 0b1111_0000, bits: 0b1110_0000)
  /// '1110xxxx 10xxxxxx 10xxxxxx'
  static let threeByteScalar = threeByteLead | continuation.repeated(2) << 8

  /// This pattern repeated in 'count' consecutive bytes.
  @inline(__always)
  func repeated(_ count: Int) -> UTF8Pattern {
    var result = self
    for i in 1..<count {
      result = result | self << (8 * i)
    }
    return result
  }

  @inline(__always)
  static func << (pattern: UTF8Pattern, shift: Int) -> UTF8Pattern {
    UTF8Pattern(mask: pattern.mask << shift, bits: pattern.bits << shift)
  }

  @inline(__always)
  static func | (lhs: UTF8Pattern, rhs: UTF8Pattern) -> UTF8Pattern {
    UTF8Pattern(mask: lhs.mask | rhs.mask, bits: lhs.bits | rhs.bits)
  }

  @inline(__always)
  func matches(_ value: some FixedWidthInteger) -> Bool {
    UInt64(truncatingIfNeeded: value) & mask == bits
  }
}

// MARK: Fast decoding of macro expansion requests

/// Decodes the same values as the synthesized `Decodable` conformances, but
/// returns `nil` instead of throwing, for anything it doesn't handle.
private extension JSONMapValue.JSONObject {
  func string(_ key: StaticString) -> String? {
    find(constant: key)?.asString()
  }

  func int(_ key: StaticString) -> Int? {
    guard let value = find(constant: key), value.is(.number) else {
      return nil
    }
    return value.asInteger(Int.self)
  }

  /// `.some(nil)` if the key is missing or `null`, `nil` if the value is invalid.
  func optional<T>(_ key: StaticString, _ decode: (JSONMapValue) -> T?) -> T?? {
    guard let value = find(constant: key), !value.isNull else {
      return .some(nil)
    }
    guard let decoded = decode(value) else {
      return nil
    }
    return .some(decoded)
  }
}

private extension PluginMessage.MacroReference {
  init?(fastJSON value: JSONMapValue) {
    guard let object = value.asObject(),
      let moduleName = object.string("moduleName"),
      let typeName = object.string("typeName"),
      let name = object.string("name")
    else {
      return nil
    }
    self.init(moduleName: moduleName, typeName: typeName, name: name)
  }
}

private extension PluginMessage.SourceLocation {
  init?(fastJSON value: JSONMapValue) {
    guard let object = value.asObject(),
      let fileID = object.string("fileID"),
      let fileName = object.string("fileName"),
      let offset = object.int("offset"),
      let line = object.int("line"),
      let column = object.int("column")
    else {
      return nil
    }
    self.init(fileID: fileID, fileName: fileName, offset: offset, line: line, column: column)
  }
}

private extension PluginMessage.Syntax {
  init?(fastJSON value: JSONMapValue) {
    guard let object = value.asObject(),
      let kind = object.string("kind").flatMap(Kind.init(rawValue:)),
      let source = object.string("source"),
      let location = object.find(constant: "location").flatMap(PluginMessage.SourceLocation.init(fastJSON:))
    else {
      return nil
    }
    self.init(kind: kind, source: source, location: location)
  }

  static func array(fastJSON value: JSONMapValue) -> [PluginMessage.Syntax]? {
    guard let array = value.asArray() else {
      return nil
    }
    var result: [PluginMessage.Syntax] = []
    for element in array {
      guard let syntax = PluginMessage.Syntax(fastJSON: element) else {
        return nil
      }
      result.append(syntax)
    }
    return result
  }
}

private extension HostToPluginMessage {
  init?(fastJSON value: JSONMapValue) {
    guard let object = value.asObject() else {
      return nil
    }
    // The message must have exactly one key, the name of the case.
    var iterator = object.makeIterator()
    guard let (key, payloadValue) = iterator.next(), iterator.next() == nil,
      let payload = payloadValue.asObject()
    else {
      return nil
    }
    // Each kind of message is decoded by its own function, so that only the
    // code for the kinds a plugin receives is ever run.
    if key.equals(toConstant: "expandAttachedMacro") {
      guard let message = Self.expandAttachedMacro(fastJSON: payload) else {
        return nil
      }
      self = message
      return
    }
    if key.equals(toConstant: "getCapability") {
      guard let message = Self.getCapability(fastJSON: payload) else {
        return nil
      }
      self = message
      return
    }
    if key.equals(toConstant: "expandFreestandingMacro") {
      guard let message = Self.expandFreestandingMacro(fastJSON: payload) else {
        return nil
      }
      self = message
      return
    }
    return nil
  }

  @inline(never)
  static func expandAttachedMacro(fastJSON payload: JSONMapValue.JSONObject) -> HostToPluginMessage? {
    guard let macro = payload.find(constant: "macro").flatMap(PluginMessage.MacroReference.init(fastJSON:)),
      let macroRole = payload.string("macroRole").flatMap(PluginMessage.MacroRole.init(rawValue:)),
      let discriminator = payload.string("discriminator"),
      let attributeSyntax = payload.find(constant: "attributeSyntax").flatMap(PluginMessage.Syntax.init(fastJSON:)),
      let declSyntax = payload.find(constant: "declSyntax").flatMap(PluginMessage.Syntax.init(fastJSON:)),
      let parentDeclSyntax = payload.optional("parentDeclSyntax", PluginMessage.Syntax.init(fastJSON:)),
      let extendedTypeSyntax = payload.optional("extendedTypeSyntax", PluginMessage.Syntax.init(fastJSON:)),
      let conformanceListSyntax = payload.optional("conformanceListSyntax", PluginMessage.Syntax.init(fastJSON:)),
      let lexicalContext = payload.optional("lexicalContext", PluginMessage.Syntax.array(fastJSON:)),
      let staticBuildConfiguration = payload.optional("staticBuildConfiguration", { $0.asString() })
    else {
      return nil
    }
    return .expandAttachedMacro(
      macro: macro,
      macroRole: macroRole,
      discriminator: discriminator,
      attributeSyntax: attributeSyntax,
      declSyntax: declSyntax,
      parentDeclSyntax: parentDeclSyntax,
      extendedTypeSyntax: extendedTypeSyntax,
      conformanceListSyntax: conformanceListSyntax,
      lexicalContext: lexicalContext,
      staticBuildConfiguration: staticBuildConfiguration
    )
  }

  @inline(never)
  static func getCapability(fastJSON payload: JSONMapValue.JSONObject) -> HostToPluginMessage? {
    guard
      let capability = payload.optional(
        "capability",
        { value -> PluginMessage.HostCapability? in
          guard let protocolVersion = value.asObject()?.int("protocolVersion") else {
            return nil
          }
          return PluginMessage.HostCapability(protocolVersion: protocolVersion)
        }
      )
    else {
      return nil
    }
    return .getCapability(capability: capability)
  }

  @inline(never)
  static func expandFreestandingMacro(fastJSON payload: JSONMapValue.JSONObject) -> HostToPluginMessage? {
    guard let macro = payload.find(constant: "macro").flatMap(PluginMessage.MacroReference.init(fastJSON:)),
      let macroRole = payload.optional("macroRole", { $0.asString().flatMap(PluginMessage.MacroRole.init(rawValue:)) }),
      let discriminator = payload.string("discriminator"),
      let syntax = payload.find(constant: "syntax").flatMap(PluginMessage.Syntax.init(fastJSON:)),
      let lexicalContext = payload.optional("lexicalContext", PluginMessage.Syntax.array(fastJSON:)),
      let staticBuildConfiguration = payload.optional("staticBuildConfiguration", { $0.asString() })
    else {
      return nil
    }
    return .expandFreestandingMacro(
      macro: macro,
      macroRole: macroRole,
      discriminator: discriminator,
      syntax: syntax,
      lexicalContext: lexicalContext,
      staticBuildConfiguration: staticBuildConfiguration
    )
  }
}

// MARK: Fast decoding of build configurations

private extension JSONMapValue {
  func stringSet() -> Set<String>? {
    guard let array = asArray() else {
      return nil
    }
    var result: Set<String> = []
    for element in array {
      guard let string = element.asString() else {
        return nil
      }
      result.insert(string)
    }
    return result
  }

  func intArray() -> [Int]? {
    guard let array = asArray() else {
      return nil
    }
    var result: [Int] = []
    for element in array {
      guard element.is(.number), let int = element.asInteger(Int.self) else {
        return nil
      }
      result.append(int)
    }
    return result
  }

  func versionTuple() -> VersionTuple? {
    guard let components = asObject()?.find(constant: "components")?.intArray(), !components.isEmpty else {
      return nil
    }
    return VersionTuple(components: components)
  }
}

private extension StaticBuildConfiguration {
  /// Decodes the same values as the synthesized `Decodable` conformance, but
  /// returns `nil` instead of throwing, for anything it doesn't handle.
  init?(fastJSON value: JSONMapValue) {
    guard let object = value.asObject(),
      let customConditions = object.find(constant: "customConditions")?.stringSet(),
      let features = object.find(constant: "features")?.stringSet(),
      let attributes = object.find(constant: "attributes")?.stringSet(),
      let targetOSs = object.find(constant: "targetOSs")?.stringSet(),
      let targetArchitectures = object.find(constant: "targetArchitectures")?.stringSet(),
      let targetEnvironments = object.find(constant: "targetEnvironments")?.stringSet(),
      let targetRuntimes = object.find(constant: "targetRuntimes")?.stringSet(),
      let targetPointerAuthenticationSchemes = object.find(constant: "targetPointerAuthenticationSchemes")?.stringSet(),
      let targetObjectFileFormats = object.find(constant: "targetObjectFileFormats")?.stringSet(),
      let targetPointerBitWidth = object.int("targetPointerBitWidth"),
      let targetAtomicBitWidths = object.find(constant: "targetAtomicBitWidths")?.intArray(),
      let endianness = object.string("endianness").flatMap(Endianness.init(rawValue:)),
      let languageMode = object.find(constant: "languageMode")?.versionTuple(),
      let compilerVersion = object.find(constant: "compilerVersion")?.versionTuple()
    else {
      return nil
    }
    self.init(
      customConditions: customConditions,
      features: features,
      attributes: attributes,
      targetOSs: targetOSs,
      targetArchitectures: targetArchitectures,
      targetEnvironments: targetEnvironments,
      targetRuntimes: targetRuntimes,
      targetPointerAuthenticationSchemes: targetPointerAuthenticationSchemes,
      targetObjectFileFormats: targetObjectFileFormats,
      targetPointerBitWidth: targetPointerBitWidth,
      targetAtomicBitWidths: targetAtomicBitWidths,
      endianness: endianness,
      languageVersion: languageMode,
      compilerVersion: compilerVersion
    )
  }
}
