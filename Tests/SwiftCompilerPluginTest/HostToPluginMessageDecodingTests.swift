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

@_spi(PluginMessage) import SwiftCompilerPluginMessageHandling
import XCTest

/// Macro expansion requests are decoded by a dedicated fast path. Decoding the
/// same message as an array element goes through `Decodable`, so both results
/// can be compared.
final class HostToPluginMessageDecodingTests: XCTestCase {
  private func assertSameAsDecodable(_ json: String, file: StaticString = #filePath, line: UInt = #line) throws {
    var json = json
    let fast = try json.withUTF8 { try JSON.decode(HostToPluginMessage.self, from: $0) }
    var arrayJSON = "[\(json)]"
    let viaDecodable = try arrayJSON.withUTF8 { try JSON.decode([HostToPluginMessage].self, from: $0) }
    XCTAssertEqual(viaDecodable.count, 1, file: file, line: line)
    let fastEncoded = try JSON.encode(fast)
    let decodableEncoded = try JSON.encode(viaDecodable[0])
    XCTAssertEqual(
      String(decoding: fastEncoded, as: UTF8.self),
      String(decoding: decodableEncoded, as: UTF8.self),
      file: file,
      line: line
    )
  }

  private let syntax = #"{"kind":"declaration","source":"struct S {}","location":{"fileID":"M/f.swift","fileName":"/tmp/f.swift","offset":10,"line":2,"column":3}}"#
  private let attribute = #"{"kind":"attribute","source":"@M","location":{"fileID":"M/f.swift","fileName":"/tmp/f.swift","offset":5,"line":1,"column":1}}"#
  private let macro = #"{"moduleName":"MyMacros","typeName":"MyMacro","name":"M"}"#

  func testAttached() throws {
    try assertSameAsDecodable(
      #"{"expandAttachedMacro":{"macro":\#(macro),"macroRole":"member","discriminator":"$s1","attributeSyntax":\#(attribute),"declSyntax":\#(syntax),"lexicalContext":[\#(syntax)],"staticBuildConfiguration":"{\"a\":\"b\\\\c\"}"}}"#
    )
    try assertSameAsDecodable(
      #"{"expandAttachedMacro":{"macro":\#(macro),"macroRole":"peer","discriminator":"","attributeSyntax":\#(attribute),"declSyntax":\#(syntax),"parentDeclSyntax":\#(syntax),"extendedTypeSyntax":null,"conformanceListSyntax":\#(syntax)}}"#
    )
  }

  func testFreestanding() throws {
    try assertSameAsDecodable(
      #"{"expandFreestandingMacro":{"macro":\#(macro),"macroRole":"expression","discriminator":"d","syntax":\#(syntax)}}"#
    )
    try assertSameAsDecodable(
      #"{"expandFreestandingMacro":{"macro":\#(macro),"discriminator":"d","syntax":\#(syntax),"lexicalContext":[]}}"#
    )
  }

  func testGetCapability() throws {
    try assertSameAsDecodable(#"{"getCapability":{"capability":{"protocolVersion":7}}}"#)
    try assertSameAsDecodable(#"{"getCapability":{"capability":{"protocolVersion":8,"extra":[1]}}}"#)
    try assertSameAsDecodable(#"{"getCapability":{"capability":null}}"#)
    try assertSameAsDecodable(#"{"getCapability":{}}"#)
  }

  func testFallsBackToDecodable() throws {
    // Other messages, and unexpected values, are decoded by `Decodable`.
    try assertSameAsDecodable(#"{"loadPluginLibrary":{"libraryPath":"/a","moduleName":"M"}}"#)
    try assertSameAsDecodable(
      #"{"expandFreestandingMacro":{"macro":\#(macro),"discriminator":"d","syntax":\#(syntax),"unknownKey":1}}"#
    )
    var invalid = #"{"expandAttachedMacro":{"macro":\#(macro),"macroRole":"unknownRole","discriminator":"d","attributeSyntax":\#(attribute),"declSyntax":\#(syntax)}}"#
    XCTAssertThrowsError(try invalid.withUTF8 { try JSON.decode(HostToPluginMessage.self, from: $0) })
  }
}
