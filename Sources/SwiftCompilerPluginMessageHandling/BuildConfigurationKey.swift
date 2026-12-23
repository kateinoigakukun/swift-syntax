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

private struct BuildConfigurationKeyBuilder {
  let input: UnsafeBufferPointer<UInt8>
  var index = 0
  var output: [UInt8] = []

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
    switch input[index] {
    case UInt8(ascii: "{"):
      return object(depth: depth)
    case UInt8(ascii: "["):
      return array(depth: depth)
    case UInt8(ascii: "\""):
      guard let end = stringEnd(from: index) else { return false }
      output.append(contentsOf: input[index..<end])
      index = end
      return true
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
        guard byte != UInt8(ascii: "\""), byte != UInt8(ascii: "["), byte != UInt8(ascii: "{") else {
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
      guard index < input.count, input[index] == UInt8(ascii: "\""), let end = stringEnd(from: index) else {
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
      if allStrings, input[index] == UInt8(ascii: "\""), let end = stringEnd(from: index) {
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
