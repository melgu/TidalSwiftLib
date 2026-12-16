//
//  MP4BoxTagWriter.swift
//  TidalSwiftLib
//
//  Created by Melvin Gundlach on 15.12.26.
//  Copyright © 2026 Melvin Gundlach. All rights reserved.
//

import Foundation

/// Writes tags as iTunes metadata by rewriting the boxes of an MP4 file, for platforms without AVFoundation
///
/// Only the `moov` box changes: the items in `moov › udta › meta › ilst` replace those of the same type, and all other boxes and items stay as they are.
/// When `moov` grows or shrinks, the offsets in `stco`, `co64` and `tfhd` that point behind it move along.
/// The file is rewritten, so an interrupted write leaves the original in place.
///
/// It's built everywhere, so the tests compare it with AVFoundation where that exists.
nonisolated enum MP4BoxTagWriter {
	enum WriteError: Error {
		case notMP4
		case truncated
		case missingMovie
		/// A layout with offsets the writer doesn't update, such as the `mfra` box
		case unsupportedLayout(String)
		case offsetOverflow
	}
	
	/// An entry of the `ilst` box
	struct Item: Equatable {
		/// The four bytes of the box type, like `©nam`
		let type: [UInt8]
		/// The well-known type of its `data` box
		let dataType: UInt32
		let value: Data
		/// For a freeform `----` item, its name under the mean `com.apple.iTunes`
		let name: String?
		
		init(type: [UInt8], dataType: UInt32, value: Data, name: String? = nil) {
			self.type = type
			self.dataType = dataType
			self.value = value
			self.name = name
		}
	}
	
	private enum DataType {
		static let implicit: UInt32 = 0
		static let utf8: UInt32 = 1
		static let jpeg: UInt32 = 13
		static let png: UInt32 = 14
		static let signedInteger: UInt32 = 21
	}
	
	/// Boxes that hold the boxes with offsets
	private static let offsetContainers: Set<String> = ["moov", "trak", "mdia", "minf", "stbl", "moof", "traf"]
	private static let copyChunkLength = 1 << 20
	
	// MARK: - Items
	
	static func items(for tags: AudioTags) -> [Item] {
		var items = [
			text("©nam", tags.title),
			text("©ART", tags.artist),
			text("©alb", tags.album),
			text("aART", tags.albumArtist),
			text("©day", tags.releaseDate),
			text("cprt", tags.copyright),
			freeformText("ISRC", tags.isrc),
		].compactMap { $0 }
		items.append(Item(type: fourCC("trkn"), dataType: DataType.implicit, value: numberPair(tags.trackNumber, of: tags.trackTotal, trailingPadding: true)))
		items.append(Item(type: fourCC("disk"), dataType: DataType.implicit, value: numberPair(tags.discNumber, of: tags.discTotal, trailingPadding: false)))
		if tags.isCompilation {
			items.append(Item(type: fourCC("cpil"), dataType: DataType.signedInteger, value: Data([1])))
		}
		if tags.isExplicit {
			items.append(Item(type: fourCC("rtng"), dataType: DataType.signedInteger, value: Data([1])))
		}
		if let cover = tags.cover {
			items.append(coverItem(cover))
		}
		return items
	}
	
	static func items(for tags: VideoTags) -> [Item] {
		var items = [
			text("©nam", tags.title),
			text("©ART", tags.artist),
			text("©day", tags.releaseDate),
		].compactMap { $0 }
		if tags.isExplicit {
			items.append(Item(type: fourCC("rtng"), dataType: DataType.signedInteger, value: Data([1])))
		}
		if let cover = tags.cover {
			items.append(coverItem(cover))
		}
		return items
	}
	
	private static func text(_ type: String, _ value: String?) -> Item? {
		guard let value, !value.isEmpty else {
			return nil
		}
		return Item(type: fourCC(type), dataType: DataType.utf8, value: Data(value.utf8))
	}
	
	/// A `----` item, as taggers like MusicBrainz Picard write tags that iTunes has no item type for
	private static func freeformText(_ name: String, _ value: String?) -> Item? {
		guard let value, !value.isEmpty else {
			return nil
		}
		return Item(type: fourCC("----"), dataType: DataType.utf8, value: Data(value.utf8), name: name)
	}
	
	private static func coverItem(_ image: Data) -> Item {
		let isPNG = ImageHeader(image)?.mimeType == "image/png"
		return Item(type: fourCC("covr"), dataType: isPNG ? DataType.png : DataType.jpeg, value: image)
	}
	
	/// `trkn` has two trailing padding bytes, `disk` doesn't
	private static func numberPair(_ number: Int, of total: Int?, trailingPadding: Bool) -> Data {
		var data = Data(count: 2)
		for value in [number, total ?? 0] {
			let clamped = UInt16(clamping: value)
			data.append(UInt8(clamped >> 8))
			data.append(UInt8(clamped & 0xFF))
		}
		if trailingPadding {
			data.append(Data(count: 2))
		}
		return data
	}
	
	/// Box types are four Latin-1 bytes, so `©` is the single byte A9
	private static func fourCC(_ type: String) -> [UInt8] {
		let bytes = type.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }
		precondition(bytes.count == 4 && type.unicodeScalars.allSatisfy { $0.value < 0x100 }, "Invalid box type \(type)")
		return bytes
	}
	
	// MARK: - Writing
	
	@concurrent
	static func write(_ items: [Item], to url: URL) async throws {
		let input = try FileHandle(forReadingFrom: url)
		defer { try? input.close() }
		let fileLength = try input.seekToEnd()
		let topLevel = try fileBoxes(in: input, length: fileLength)
		guard topLevel.first?.type == "ftyp" else {
			throw WriteError.notMP4
		}
		// Its track fragment offsets are absolute
		guard !topLevel.contains(where: { $0.type == "mfra" }) else {
			throw WriteError.unsupportedLayout("mfra")
		}
		let movies = topLevel.filter { $0.type == "moov" }
		guard movies.count == 1, let movie = movies.first else {
			throw WriteError.missingMovie
		}
		
		var newMovie = try rebuiltMovie(read(input, from: movie.start, count: movie.end - movie.start), items: items)
		let delta = Int64(newMovie.count) - Int64(movie.end - movie.start)
		try shiftOffsets(in: &newMovie, range: 0..<newMovie.count, by: delta, behind: movie.end)
		
		let temporaryDirectory = try FileManager.default.replacementDirectory(for: url)
		defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
		let temporaryUrl = temporaryDirectory.appendingPathComponent(url.lastPathComponent)
		FileManager.default.createFile(atPath: temporaryUrl.path, contents: nil)
		let output = try FileHandle(forWritingTo: temporaryUrl)
		defer { try? output.close() }
		
		for box in topLevel {
			if box.start == movie.start {
				try output.write(contentsOf: Data(newMovie))
			} else if box.type == "moof", box.start > movie.start {
				var fragment = try read(input, from: box.start, count: box.end - box.start)
				try shiftOffsets(in: &fragment, range: 0..<fragment.count, by: delta, behind: movie.end)
				try output.write(contentsOf: Data(fragment))
			} else {
				try copy(from: input, start: box.start, end: box.end, to: output)
			}
		}
		try output.close()
		// Windows can't replace a file that is still open
		try input.close()
		
		try FileManager.default.replaceItem(at: url, withItemAt: temporaryUrl)
	}
	
	/// The `moov` box with the items in `udta › meta › ilst`, which it adds where they're missing
	private static func rebuiltMovie(_ bytes: [UInt8], items: [Item]) throws -> [UInt8] {
		guard let movie = try boxes(in: bytes, 0..<bytes.count).first, movie.type == "moov" else {
			throw WriteError.missingMovie
		}
		var body = [UInt8]()
		var hasUserData = false
		for child in try boxes(in: bytes, movie.contentStart..<movie.end) {
			if child.type == "udta", !hasUserData {
				hasUserData = true
				var userData = [UInt8]()
				var hasMetadata = false
				for entry in try boxes(in: bytes, child.contentStart..<child.end) {
					if entry.type == "meta", !hasMetadata {
						hasMetadata = true
						userData += try mergedMetaBox(bytes, entry, items: items)
					} else {
						userData += bytes[entry.start..<entry.end]
					}
				}
				if !hasMetadata {
					userData += metaBox(items)
				}
				body += box(fourCC("udta"), userData)
			} else {
				body += bytes[child.start..<child.end]
			}
		}
		if !hasUserData {
			body += box(fourCC("udta"), metaBox(items))
		}
		return box(fourCC("moov"), body)
	}
	
	/// The item types the writer sets. They replace existing ones, while other items stay, such as `iTunSMPB`,
	/// which holds the encoder delay and padding that AAC needs for gapless playback.
	private static let writtenTypes: Set<[UInt8]> = Set(["©nam", "©ART", "©alb", "aART", "©day", "cprt", "trkn", "disk", "cpil", "rtng", "covr"].map(fourCC))
	/// The names of the `----` items the writer sets, under the mean ``freeformMean``
	private static let writtenFreeformNames: Set<String> = ["ISRC"]
	private static let freeformMean = "com.apple.iTunes"
	
	private static func isWritten(_ bytes: [UInt8], _ item: Box) throws -> Bool {
		let type = Array(bytes[(item.start + 4)..<(item.start + 8)])
		if writtenTypes.contains(type) {
			return true
		}
		guard type == fourCC("----") else {
			return false
		}
		var mean: String?
		var name: String?
		for child in try boxes(in: bytes, item.contentStart..<item.end) where child.type == "mean" || child.type == "name" {
			// Full boxes, with version and flags before the text
			guard child.end - child.contentStart >= 4 else {
				throw WriteError.truncated
			}
			let text = String(decoding: bytes[(child.contentStart + 4)..<child.end], as: UTF8.self)
			if child.type == "mean" {
				mean = text
			} else {
				name = text
			}
		}
		return mean == freeformMean && name.map(writtenFreeformNames.contains) == true
	}
	
	/// The existing `meta` box, with the items replacing those of the same type in its `ilst`
	private static func mergedMetaBox(_ bytes: [UInt8], _ meta: Box, items: [Item]) throws -> [UInt8] {
		// A full box, with version and flags before its children
		guard meta.end - meta.contentStart >= 4 else {
			throw WriteError.truncated
		}
		var body = Array(bytes[meta.contentStart..<(meta.contentStart + 4)])
		var hasList = false
		for child in try boxes(in: bytes, (meta.contentStart + 4)..<meta.end) {
			if child.type == "ilst", !hasList {
				hasList = true
				let kept = try boxes(in: bytes, child.contentStart..<child.end).filter { item in
					try !isWritten(bytes, item)
				}
				body += box(fourCC("ilst"), kept.flatMap { bytes[$0.start..<$0.end] } + itemBoxes(items))
			} else {
				body += bytes[child.start..<child.end]
			}
		}
		if !hasList {
			body += box(fourCC("ilst"), itemBoxes(items))
		}
		return box(fourCC("meta"), body)
	}
	
	/// A full box with the `mdir` handler and the item list, as iTunes writes it
	private static func metaBox(_ items: [Item]) -> [UInt8] {
		let handler = box(fourCC("hdlr"), [0, 0, 0, 0] + [0, 0, 0, 0] + fourCC("mdir") + fourCC("appl") + [UInt8](repeating: 0, count: 8) + [0])
		return box(fourCC("meta"), [0, 0, 0, 0] + handler + box(fourCC("ilst"), itemBoxes(items)))
	}
	
	private static func itemBoxes(_ items: [Item]) -> [UInt8] {
		items.flatMap { item in
			let data = box(fourCC("data"), bigEndian(UInt64(item.dataType), byteCount: 4) + [0, 0, 0, 0] + [UInt8](item.value))
			guard let name = item.name else {
				return box(item.type, data)
			}
			let mean = box(fourCC("mean"), [0, 0, 0, 0] + Array(freeformMean.utf8))
			return box(item.type, mean + box(fourCC("name"), [0, 0, 0, 0] + Array(name.utf8)) + data)
		}
	}
	
	private static func box(_ type: [UInt8], _ body: [UInt8]) -> [UInt8] {
		let size = 8 + body.count
		if size <= UInt32.max {
			return bigEndian(UInt64(size), byteCount: 4) + type + body
		}
		return bigEndian(1, byteCount: 4) + type + bigEndian(UInt64(size + 8), byteCount: 8) + body
	}
	
	/// Adds `delta` to the offsets in `stco`, `co64` and `tfhd` that point at or behind `threshold`, the end of the old `moov`
	private static func shiftOffsets(in bytes: inout [UInt8], range: Range<Int>, by delta: Int64, behind threshold: UInt64) throws {
		guard delta != 0 else {
			return
		}
		func shifted(_ offset: UInt64, maximum: UInt64) throws -> UInt64? {
			guard offset >= threshold else {
				return nil
			}
			let (result, overflow) = Int64(bitPattern: offset).addingReportingOverflow(delta)
			guard !overflow, result >= 0, UInt64(result) <= maximum else {
				throw WriteError.offsetOverflow
			}
			return UInt64(result)
		}
		
		for box in try boxes(in: bytes, range) {
			switch box.type {
			case _ where offsetContainers.contains(box.type):
				try shiftOffsets(in: &bytes, range: box.contentStart..<box.end, by: delta, behind: threshold)
			case "stco", "co64":
				let entryLength = box.type == "stco" ? 4 : 8
				guard box.end - box.contentStart >= 8 else {
					throw WriteError.truncated
				}
				let count = Int(readBigEndian(bytes, at: box.contentStart + 4, byteCount: 4))
				guard count <= (box.end - box.contentStart - 8) / entryLength else {
					throw WriteError.truncated
				}
				for index in 0..<count {
					let position = box.contentStart + 8 + index * entryLength
					let offset = readBigEndian(bytes, at: position, byteCount: entryLength)
					if let newOffset = try shifted(offset, maximum: entryLength == 4 ? UInt64(UInt32.max) : UInt64(Int64.max)) {
						bytes.replaceSubrange(position..<position + entryLength, with: bigEndian(newOffset, byteCount: entryLength))
					}
				}
			case "tfhd":
				guard box.end - box.contentStart >= 8 else {
					throw WriteError.truncated
				}
				let flags = readBigEndian(bytes, at: box.contentStart + 1, byteCount: 3)
				// base-data-offset-present, absolute unlike the offsets relative to the fragment
				guard flags & 0x000001 != 0 else {
					continue
				}
				let position = box.contentStart + 8
				guard box.end - position >= 8 else {
					throw WriteError.truncated
				}
				let offset = readBigEndian(bytes, at: position, byteCount: 8)
				if let newOffset = try shifted(offset, maximum: UInt64(Int64.max)) {
					bytes.replaceSubrange(position..<position + 8, with: bigEndian(newOffset, byteCount: 8))
				}
			default:
				continue
			}
		}
	}
	
	// MARK: - Boxes
	
	private struct Box {
		let type: String
		let start: Int
		let headerLength: Int
		let end: Int
		
		var contentStart: Int {
			start + headerLength
		}
	}
	
	private struct FileBox {
		let type: String
		let start: UInt64
		let end: UInt64
	}
	
	/// The boxes one after the other in `range`
	private static func boxes(in bytes: [UInt8], _ range: Range<Int>) throws -> [Box] {
		var result = [Box]()
		var index = range.lowerBound
		while index < range.upperBound {
			let remaining = range.upperBound - index
			// QuickTime ends some lists with four zero bytes
			guard remaining >= 8 else {
				guard bytes[index..<range.upperBound].allSatisfy({ $0 == 0 }) else {
					throw WriteError.truncated
				}
				break
			}
			var size = Int(readBigEndian(bytes, at: index, byteCount: 4))
			var headerLength = 8
			if size == 1 {
				guard remaining >= 16, let largeSize = Int(exactly: readBigEndian(bytes, at: index + 8, byteCount: 8)) else {
					throw WriteError.truncated
				}
				size = largeSize
				headerLength = 16
			} else if size == 0 {
				size = remaining
			}
			guard size >= headerLength, size <= remaining else {
				throw WriteError.truncated
			}
			result.append(Box(type: typeName(bytes[(index + 4)..<(index + 8)]), start: index, headerLength: headerLength, end: index + size))
			index += size
		}
		return result
	}
	
	/// The top-level boxes, read from their headers alone
	private static func fileBoxes(in handle: FileHandle, length: UInt64) throws -> [FileBox] {
		var result = [FileBox]()
		var offset: UInt64 = 0
		while offset < length {
			guard length - offset >= 8 else {
				throw WriteError.truncated
			}
			let header = try read(handle, from: offset, count: min(16, length - offset))
			var size = readBigEndian(header, at: 0, byteCount: 4)
			var headerLength: UInt64 = 8
			if size == 1 {
				guard header.count == 16 else {
					throw WriteError.truncated
				}
				size = readBigEndian(header, at: 8, byteCount: 8)
				headerLength = 16
			} else if size == 0 {
				size = length - offset
			}
			guard size >= headerLength, size <= length - offset else {
				throw result.isEmpty ? WriteError.notMP4 : WriteError.truncated
			}
			result.append(FileBox(type: typeName(header[4..<8]), start: offset, end: offset + size))
			offset += size
		}
		return result
	}
	
	private static func typeName(_ bytes: ArraySlice<UInt8>) -> String {
		String(bytes.map { Character(Unicode.Scalar($0)) })
	}
	
	// MARK: - Bytes
	
	private static func read(_ handle: FileHandle, from offset: UInt64, count: UInt64) throws -> [UInt8] {
		try handle.seek(toOffset: offset)
		let data = try handle.read(upToCount: Int(count)) ?? Data()
		guard data.count == count else {
			throw WriteError.truncated
		}
		return [UInt8](data)
	}
	
	private static func copy(from input: FileHandle, start: UInt64, end: UInt64, to output: FileHandle) throws {
		try input.seek(toOffset: start)
		var remaining = end - start
		while remaining > 0 {
			let chunk = try input.read(upToCount: Int(min(remaining, UInt64(copyChunkLength)))) ?? Data()
			guard !chunk.isEmpty else {
				throw WriteError.truncated
			}
			try output.write(contentsOf: chunk)
			remaining -= UInt64(chunk.count)
		}
	}
	
	private static func readBigEndian(_ bytes: [UInt8], at index: Int, byteCount: Int) -> UInt64 {
		bytes[index..<(index + byteCount)].reduce(0) { $0 << 8 | UInt64($1) }
	}
	
	private static func bigEndian(_ value: UInt64, byteCount: Int) -> [UInt8] {
		stride(from: (byteCount - 1) * 8, through: 0, by: -8).map { UInt8(truncatingIfNeeded: value >> UInt64($0)) }
	}
}
