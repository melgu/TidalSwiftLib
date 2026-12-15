//
//  PortableFallbackTests.swift
//  TidalSwiftLibTests
//

#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
import Testing
@testable import TidalSwiftLib

/// The stand-ins for ImageIO and CryptoKit outside Apple's platforms, checked against those where they exist
struct ImageHeaderTests {
	@Test(arguments: [
		(TestImages.png, ImageHeader(mimeType: "image/png", width: 2, height: 3, bitsPerComponent: 8, hasAlpha: false)),
		(TestImages.pngWithAlpha, ImageHeader(mimeType: "image/png", width: 4, height: 5, bitsPerComponent: 8, hasAlpha: true)),
		(TestImages.jpeg, ImageHeader(mimeType: "image/jpeg", width: 5, height: 7, bitsPerComponent: 8, hasAlpha: false)),
	])
	func readsHeader(_ image: Data, expected: ImageHeader) {
		#expect(ImageHeader(image) == expected)
	}
	
	@Test(arguments: [TestImages.png, TestImages.pngWithAlpha, TestImages.jpeg])
	func matchesTagWriter(_ image: Data) {
		// ImageIO on Apple's platforms, the header everywhere else
		#expect(ImageHeader(image) == FLACTagWriter.imageHeader(of: image))
	}
	
	@Test(arguments: [
		Data(),
		Data("not an image".utf8),
		TestImages.png.prefix(20),
		TestImages.jpeg.prefix(40),
		Data([0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x11]),
	])
	func rejectsBrokenImage(_ data: Data) {
		#expect(ImageHeader(data) == nil)
	}
}

struct PortableSHA256Tests {
	private static func hex(_ bytes: [UInt8]) -> String {
		bytes.map { String(format: "%02x", $0) }.joined()
	}
	
	/// From FIPS 180-2, plus inputs around the 55 and 64 byte block boundaries
	@Test(arguments: [
		("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
		("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
		("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq", "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),
		(String(repeating: "a", count: 55), "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318"),
		(String(repeating: "a", count: 56), "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a"),
		(String(repeating: "a", count: 64), "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb"),
	])
	func matchesKnownDigest(_ input: String, digest: String) {
		#expect(Self.hex(PortableSHA256.hash(data: Data(input.utf8))) == digest)
	}
	
	@Test func hashesMillionCharacters() {
		let input = Data(repeating: UInt8(ascii: "a"), count: 1_000_000)
		#expect(Self.hex(PortableSHA256.hash(data: input)) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
	}

#if canImport(CryptoKit)
	@Test func matchesCryptoKit() {
		for length in 0..<300 {
			let data = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ length) })
			#expect(PortableSHA256.hash(data: data) == Array(SHA256.hash(data: data)), "\(length) bytes")
		}
	}
#endif
}
