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

@_spi(PluginMessage) @testable import SwiftCompilerPluginMessageHandling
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

  private func staticBuildConfiguration(of message: HostToPluginMessage) -> String? {
    switch message {
    case .expandAttachedMacro(_, _, _, _, _, _, _, _, _, let configuration),
      .expandFreestandingMacro(_, _, _, _, _, let configuration):
      return configuration
    default:
      return nil
    }
  }

  /// A large configuration is remembered across messages; one with its sets in
  /// another order may decode to the remembered string, which must still be
  /// the same configuration.
  func testReorderedBuildConfigurations() throws {
    let features = (0..<100).map { #"\"Feature\#($0)\""# }
    var messageCount = 0
    func message(_ features: [String], pointerWidth: Int = 64) -> String {
      let configuration = #"{\"features\":[\#(features.joined(separator: ","))],\"pointerWidth\":\#(pointerWidth)}"#
      // A long source with escapes, which differs in every message, is decoded
      // before the configuration.
      messageCount += 1
      let source = String(repeating: #"let x = \"y\"\n"#, count: 100) + "\(messageCount)"
      let syntax = #"{"kind":"expression","source":"\#(source)","location":{"fileID":"M/f.swift","fileName":"/tmp/f.swift","offset":10,"line":2,"column":3}}"#
      return #"{"expandFreestandingMacro":{"macro":\#(macro),"discriminator":"d","syntax":\#(syntax),"staticBuildConfiguration":"\#(configuration)"}}"#
    }
    func key(_ json: String) -> String? {
      var json = json
      return json.withUTF8 { canonicalBuildConfigurationKey($0) }.map { String(decoding: $0, as: UTF8.self) }
    }
    let messages = [
      message(features),
      message(features),
      message(features.reversed()),
      message(features.reversed(), pointerWidth: 32),
      message(Array(features.dropFirst())),
      message(Array(features[50...] + features[..<50])),
      message(features),
    ]
    var decodedConfigurations: [String] = []
    for json in messages {
      var json = json
      let decoded = try json.withUTF8 { try JSON.decode(HostToPluginMessage.self, from: $0) }
      var arrayJSON = "[\(json)]"
      let expected = try arrayJSON.withUTF8 { try JSON.decode([HostToPluginMessage].self, from: $0) }
      let configuration = try XCTUnwrap(staticBuildConfiguration(of: decoded))
      let expectedConfiguration = try XCTUnwrap(staticBuildConfiguration(of: expected[0]))
      XCTAssertNotNil(key(expectedConfiguration))
      XCTAssertEqual(key(configuration), key(expectedConfiguration))
      decodedConfigurations.append(configuration)
    }
    // The reordered configuration decodes to the remembered one.
    XCTAssertEqual(decodedConfigurations[2], decodedConfigurations[0])
    XCTAssertNotEqual(decodedConfigurations[3], decodedConfigurations[0])
  }
}
