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


@_spi(PluginMessage) import SwiftCompilerPluginMessageHandling
import XCTest

/// Forwards to `PluginToHostMessage`'s synthesized `Encodable` conformance,
/// so `JSON.encode` takes the generic path instead of the direct one.
private struct ViaEncodable: Encodable {
  var message: PluginToHostMessage

  func encode(to encoder: any Encoder) throws {
    try message.encode(to: encoder)
  }
}

final class PluginToHostMessageEncodingTests: XCTestCase {
  private func assertSameEncoding(_ message: PluginToHostMessage, file: StaticString = #filePath, line: UInt = #line) throws {
    let direct = try JSON.encode(message)
    let generic = try JSON.encode(ViaEncodable(message: message))
    XCTAssertEqual(String(decoding: direct, as: UTF8.self), String(decoding: generic, as: UTF8.self), file: file, line: line)
  }

  private let diagnostics: [PluginMessage.Diagnostic] = [
    .init(
      message: "a \"quoted\"\nmessage ✅",
      severity: .error,
      position: .init(fileName: "/tmp/a b.swift", offset: 12),
      highlights: [.init(fileName: "f.swift", startOffset: 1, endOffset: 20)],
      notes: [.init(position: .init(fileName: "f.swift", offset: -1), message: "note\t\u{1}")],
      fixIts: []
    ),
    .init(
      message: "warn",
      severity: .warning,
      position: .invalid,
      highlights: [],
      notes: [],
      fixIts: []
    ),
    .init(message: "", severity: .note, position: .invalid, highlights: [], notes: [], fixIts: []),
    .init(message: "r", severity: .remark, position: .invalid, highlights: [.invalid, .invalid], notes: [], fixIts: []),
  ]

  /// `FixIt`'s initializer is internal, so diagnostics with fix-its are decoded.
  private func diagnosticsWithFixIts() throws -> [PluginMessage.Diagnostic] {
    let json = """
      [{"message":"m","severity":"error","position":{"fileName":"f","offset":3},"highlights":[],"notes":[],
        "fixIts":[{"message":"fix","changes":[]},
                  {"message":"fix \\\\ it","changes":[{"range":{"fileName":"f","startOffset":1,"endOffset":2},"newText":"x"},
                                               {"range":{"fileName":"g","startOffset":0,"endOffset":0},"newText":""}]}]}]
      """
    return try Array(json.utf8).withUnsafeBufferPointer {
      try JSON.decode([PluginMessage.Diagnostic].self, from: $0)
    }
  }

  func testCapability() throws {
    try assertSameEncoding(.getCapabilityResult(capability: .init(protocolVersion: 8)))
    try assertSameEncoding(.getCapabilityResult(capability: .init(protocolVersion: 0, features: [])))
    try assertSameEncoding(
      .getCapabilityResult(capability: .init(protocolVersion: 7, features: ["load-plugin-library", "x\"y"]))
    )
  }

  func testExpansionResults() throws {
    for source in [nil, "", "struct S {}\n", "let s = \"\\(x)\" // é\r\n"] as [String?] {
      try assertSameEncoding(.expandMacroResult(expandedSource: source, diagnostics: []))
      try assertSameEncoding(.expandMacroResult(expandedSource: source, diagnostics: diagnostics))
      try assertSameEncoding(.expandFreestandingMacroResult(expandedSource: source, diagnostics: diagnostics))
      try assertSameEncoding(.expandMacroResult(expandedSource: source, diagnostics: try diagnosticsWithFixIts()))
    }
    for sources in [nil, [], ["a", "b\n"]] as [[String]?] {
      try assertSameEncoding(.expandAttachedMacroResult(expandedSources: sources, diagnostics: diagnostics))
    }
  }

  func testLoadPluginLibraryResult() throws {
    try assertSameEncoding(.loadPluginLibraryResult(loaded: true, diagnostics: []))
    try assertSameEncoding(.loadPluginLibraryResult(loaded: false, diagnostics: diagnostics))
  }
}
