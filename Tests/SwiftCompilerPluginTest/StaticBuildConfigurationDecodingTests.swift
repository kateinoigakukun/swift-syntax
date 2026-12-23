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
import SwiftIfConfig
import XCTest

/// Build configurations are decoded by a dedicated fast path. Decoding the
/// same configuration as an array element goes through `Decodable`, so both
/// results can be compared.
final class StaticBuildConfigurationDecodingTests: XCTestCase {
  private func decodeBothWays(_ json: String) throws -> (fast: StaticBuildConfiguration, viaDecodable: StaticBuildConfiguration) {
    var json = json
    let fast = try json.withUTF8 { try JSON.decode(StaticBuildConfiguration.self, from: $0) }
    var arrayJSON = "[\(json)]"
    let viaDecodable = try arrayJSON.withUTF8 { try JSON.decode([StaticBuildConfiguration].self, from: $0) }
    XCTAssertEqual(viaDecodable.count, 1)
    return (fast, viaDecodable[0])
  }

  private func assertSameAsDecodable(_ json: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let (a, b) = try decodeBothWays(json)
    XCTAssertEqual(a.customConditions, b.customConditions, file: file, line: line)
    XCTAssertEqual(a.features, b.features, file: file, line: line)
    XCTAssertEqual(a.attributes, b.attributes, file: file, line: line)
    XCTAssertEqual(a.targetOSs, b.targetOSs, file: file, line: line)
    XCTAssertEqual(a.targetArchitectures, b.targetArchitectures, file: file, line: line)
    XCTAssertEqual(a.targetEnvironments, b.targetEnvironments, file: file, line: line)
    XCTAssertEqual(a.targetRuntimes, b.targetRuntimes, file: file, line: line)
    XCTAssertEqual(a.targetPointerAuthenticationSchemes, b.targetPointerAuthenticationSchemes, file: file, line: line)
    XCTAssertEqual(a.targetObjectFileFormats, b.targetObjectFileFormats, file: file, line: line)
    XCTAssertEqual(a.targetPointerBitWidth, b.targetPointerBitWidth, file: file, line: line)
    XCTAssertEqual(a.targetAtomicBitWidths, b.targetAtomicBitWidths, file: file, line: line)
    XCTAssertEqual(a.endianness, b.endianness, file: file, line: line)
    XCTAssertEqual(a.languageMode.components, b.languageMode.components, file: file, line: line)
    XCTAssertEqual(a.compilerVersion.components, b.compilerVersion.components, file: file, line: line)
  }

  private func configuration(
    customConditions: String = #"["DEBUG","SWIFT_PACKAGE","DEBUG"]"#,
    endianness: String = #""little""#,
    languageMode: String = #"{"components":[6]}"#,
    extra: String = ""
  ) -> String {
    """
    {"customConditions":\(customConditions),"features":["ParameterPacks","StrictConcurrency"],\
    "attributes":["available","objc"],"targetOSs":["Linux"],"targetArchitectures":["x86_64"],\
    "targetEnvironments":["gnu"],"targetRuntimes":["_Native","_multithreaded"],\
    "targetPointerAuthenticationSchemes":["_none"],"targetObjectFileFormats":["ELF"],\
    "targetPointerBitWidth":64,"targetAtomicBitWidths":[8,16,32,64],"endianness":\(endianness),\
    "languageMode":\(languageMode),"compilerVersion":{"components":[6,4,0,1,2]}\(extra)}
    """
  }

  func testSameAsDecodable() throws {
    try assertSameAsDecodable(configuration())
    try assertSameAsDecodable(configuration(customConditions: "[]", endianness: #""big""#, extra: #","unknown":{}"#))
    try assertSameAsDecodable(configuration(languageMode: #"{"components":[5,10]}"#))
  }

  func testFallsBackToDecodable() throws {
    // `Decodable` accepts an empty version, which `VersionTuple.init` rejects.
    try assertSameAsDecodable(configuration(languageMode: #"{"components":[]}"#))
    // Invalid configurations are reported by `Decodable`.
    var invalid = configuration(endianness: #""middle""#)
    XCTAssertThrowsError(try invalid.withUTF8 { try JSON.decode(StaticBuildConfiguration.self, from: $0) })
    var missing = #"{"customConditions":[]}"#
    XCTAssertThrowsError(try missing.withUTF8 { try JSON.decode(StaticBuildConfiguration.self, from: $0) })
  }
}
