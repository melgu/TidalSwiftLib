//
//  ImageHeader.swift
//  TidalSwiftLib
//
//  Created by Melvin Gundlach on 15.12.26.
//  Copyright © 2026 Melvin Gundlach. All rights reserved.
//

import Foundation

/// The format and size of a JPEG or PNG image, read from its header, for platforms without ImageIO
///
/// It's built everywhere, so the tests compare it with ImageIO where that exists.
nonisolated struct ImageHeader: Equatable {
	let mimeType: String
	let width: Int
	let height: Int
	let bitsPerComponent: Int
	let hasAlpha: Bool
	
	init(mimeType: String, width: Int, height: Int, bitsPerComponent: Int, hasAlpha: Bool) {
		self.mimeType = mimeType
		self.width = width
		self.height = height
		self.bitsPerComponent = bitsPerComponent
		self.hasAlpha = hasAlpha
	}
	
	/// Returns nil for other formats and broken headers
	init?(_ data: Data) {
		let bytes = [UInt8](data)
		if let png = Self.png(bytes) {
			self = png
		} else if let jpeg = Self.jpeg(bytes) {
			self = jpeg
		} else {
			return nil
		}
	}
	
	private static func bigEndian(_ bytes: [UInt8], at index: Int, byteCount: Int) -> Int {
		bytes[index..<index + byteCount].reduce(0) { $0 << 8 | Int($1) }
	}
	
	/// The `IHDR` chunk comes first, right after the signature
	private static func png(_ bytes: [UInt8]) -> ImageHeader? {
		let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
		guard bytes.count >= 29, bytes.starts(with: signature), bytes[12..<16].elementsEqual("IHDR".utf8) else {
			return nil
		}
		// Grayscale with alpha and RGBA
		let colorType = bytes[25]
		return ImageHeader(
			mimeType: "image/png",
			width: bigEndian(bytes, at: 16, byteCount: 4),
			height: bigEndian(bytes, at: 20, byteCount: 4),
			bitsPerComponent: Int(bytes[24]),
			hasAlpha: colorType == 4 || colorType == 6
		)
	}
	
	/// Walks the segments up to the first start of frame, which holds the size
	private static func jpeg(_ bytes: [UInt8]) -> ImageHeader? {
		guard bytes.starts(with: [0xFF, 0xD8]) else {
			return nil
		}
		var index = 2
		while index + 4 <= bytes.count {
			guard bytes[index] == 0xFF else {
				return nil
			}
			let marker = bytes[index + 1]
			// Fill bytes before a marker
			if marker == 0xFF {
				index += 1
				continue
			}
			// Markers without a length
			if marker == 0x01 || (0xD0...0xD7).contains(marker) {
				index += 2
				continue
			}
			let length = bigEndian(bytes, at: index + 2, byteCount: 2)
			// SOF0 to SOF15, except DHT, JPG and DAC, which share the range
			if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) {
				guard index + 9 < bytes.count else {
					return nil
				}
				return ImageHeader(
					mimeType: "image/jpeg",
					width: bigEndian(bytes, at: index + 7, byteCount: 2),
					height: bigEndian(bytes, at: index + 5, byteCount: 2),
					bitsPerComponent: Int(bytes[index + 4]),
					hasAlpha: false
				)
			}
			index += 2 + length
		}
		return nil
	}
}
