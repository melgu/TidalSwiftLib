//
//  MP4BoxTagWriterTests.swift
//  TidalSwiftLibTests
//

import Foundation
import Testing
@testable import TidalSwiftLib

/// Builds and reads the few boxes the tests need
nonisolated enum Boxes {
	struct Box {
		let type: String
		let start: Int
		let contentStart: Int
		let end: Int
	}
	
	static func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
		uint32(UInt32(8 + body.count)) + type.unicodeScalars.map { UInt8($0.value) } + body
	}
	
	static func fullBox(_ type: String, flags: UInt32 = 0, _ body: [UInt8]) -> [UInt8] {
		box(type, uint32(flags) + body)
	}
	
	static func uint32(_ value: UInt32) -> [UInt8] {
		(0..<4).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
	}
	
	static func uint64(_ value: UInt64) -> [UInt8] {
		(0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
	}
	
	static func number(_ bytes: [UInt8], at index: Int, byteCount: Int) -> UInt64 {
		bytes[index..<(index + byteCount)].reduce(0) { $0 << 8 | UInt64($1) }
	}
	
	static func children(_ bytes: [UInt8], _ range: Range<Int>) -> [Box] {
		var result = [Box]()
		var index = range.lowerBound
		while index + 8 <= range.upperBound {
			let size = Int(number(bytes, at: index, byteCount: 4))
			let type = String(bytes[(index + 4)..<(index + 8)].map { Character(Unicode.Scalar($0)) })
			// The full box `meta` has its version and flags before its children
			let contentStart = index + 8 + (type == "meta" ? 4 : 0)
			result.append(Box(type: type, start: index, contentStart: contentStart, end: index + size))
			index += size
		}
		return result
	}
	
	/// All boxes at the end of a path of types, like `moov`, `udta`, `meta`
	static func find(_ path: [String], in bytes: [UInt8]) -> [Box] {
		var level = [Box(type: "", start: 0, contentStart: 0, end: bytes.count)]
		for type in path {
			level = level.flatMap { children(bytes, $0.contentStart..<$0.end).filter { $0.type == type } }
		}
		return level
	}
	
	/// The items of the `ilst` box, by type, and freeform items by `----:<mean>:<name>`
	static func items(in bytes: [UInt8]) -> [String: (dataType: UInt64, value: [UInt8])] {
		var result = [String: (dataType: UInt64, value: [UInt8])]()
		for list in find(["moov", "udta", "meta", "ilst"], in: bytes) {
			for item in children(bytes, list.contentStart..<list.end) {
				let entries = children(bytes, item.contentStart..<item.end)
				guard let data = entries.first(where: { $0.type == "data" }) else {
					continue
				}
				func text(_ type: String) -> String {
					entries.first { $0.type == type }.map { String(decoding: bytes[($0.contentStart + 4)..<$0.end], as: UTF8.self) } ?? ""
				}
				let key = item.type == "----" ? "----:\(text("mean")):\(text("name"))" : item.type
				result[key] = (number(bytes, at: data.contentStart, byteCount: 4), Array(bytes[(data.contentStart + 8)..<data.end]))
			}
		}
		return result
	}
}

nonisolated private let tags = AudioTags(
	title: "Get Lucky",
	artist: "Daft Punk",
	album: "Random Access Memories",
	albumArtist: "Daft Punk",
	trackNumber: 8,
	trackTotal: 13,
	discNumber: 1,
	discTotal: 2,
	releaseDate: "2013-05-17",
	copyright: nil,
	isrc: nil,
	isCompilation: false,
	isExplicit: true,
	cover: nil
)

nonisolated private let ftyp = Boxes.box("ftyp", Array("M4A ".utf8) + Boxes.uint32(0) + Array("M4A isom".utf8))
nonisolated private let chunks = ["FIRST-CHUNK", "SECOND-CHUNK"].map { Array($0.utf8) }

struct MP4BoxTagWriterTests {
	/// A file whose chunk offsets point at `chunks` in its `mdat`
	static func file(movieFirst: Bool, largeOffsets: Bool = false, userData: [UInt8]? = nil) -> [UInt8] {
		func movie(offsets: [UInt64]) -> [UInt8] {
			let table = largeOffsets
				? Boxes.fullBox("co64", Boxes.uint32(UInt32(offsets.count)) + offsets.flatMap(Boxes.uint64))
				: Boxes.fullBox("stco", Boxes.uint32(UInt32(offsets.count)) + offsets.flatMap { Boxes.uint32(UInt32($0)) })
			let track = Boxes.box("trak", Boxes.box("mdia", Boxes.box("minf", Boxes.box("stbl", table))))
			return Boxes.box("moov", track + (userData.map { Boxes.box("udta", $0) } ?? []))
		}
		let mediaData = Boxes.box("mdat", chunks.flatMap { $0 })
		let movieLength = movie(offsets: [0, 0]).count
		let dataStart = UInt64(ftyp.count + 8 + (movieFirst ? movieLength : 0))
		let offsets = [dataStart, dataStart + UInt64(chunks[0].count)]
		return movieFirst ? ftyp + movie(offsets: offsets) + mediaData : ftyp + mediaData + movie(offsets: offsets)
	}
	
	static func write(_ bytes: [UInt8], tags: AudioTags = tags) async throws -> [UInt8] {
		let directory = try TemporaryDirectory()
		let url = directory.url.appendingPathComponent("track.m4a")
		try Data(bytes).write(to: url)
		try await MP4BoxTagWriter.write(MP4BoxTagWriter.items(for: tags), to: url)
		return try [UInt8](Data(contentsOf: url))
	}
	
	/// The bytes each chunk offset points at
	static func chunksAtOffsets(in bytes: [UInt8]) -> [[UInt8]] {
		let tables = Boxes.find(["moov", "trak", "mdia", "minf", "stbl", "stco"], in: bytes).map { ($0, 4) }
			+ Boxes.find(["moov", "trak", "mdia", "minf", "stbl", "co64"], in: bytes).map { ($0, 8) }
		return tables.flatMap { table, entryLength in
			let count = Int(Boxes.number(bytes, at: table.contentStart + 4, byteCount: 4))
			return (0..<count).map { index in
				let offset = Int(Boxes.number(bytes, at: table.contentStart + 8 + index * entryLength, byteCount: entryLength))
				return Array(bytes[offset..<min(offset + chunks[index].count, bytes.count)])
			}
		}
	}
	
	@Test(arguments: [(true, false), (true, true), (false, false)])
	func keepsChunkOffsetsPointingAtAudio(movieFirst: Bool, largeOffsets: Bool) async throws {
		let original = Self.file(movieFirst: movieFirst, largeOffsets: largeOffsets)
		#expect(Self.chunksAtOffsets(in: original) == chunks)
		
		let tagged = try await Self.write(original)
		#expect(tagged.count > original.count)
		#expect(Self.chunksAtOffsets(in: tagged) == chunks)
	}
	
	@Test func writesItems() async throws {
		var withCover = tags
		withCover.cover = TestImages.png
		let items = Boxes.items(in: try await Self.write(Self.file(movieFirst: true), tags: withCover))
		
		#expect(items["©nam"]?.dataType == 1)
		#expect(items["©nam"]?.value == Array("Get Lucky".utf8))
		#expect(items["©ART"]?.value == Array("Daft Punk".utf8))
		#expect(items["©alb"]?.value == Array("Random Access Memories".utf8))
		#expect(items["aART"]?.value == Array("Daft Punk".utf8))
		#expect(items["©day"]?.value == Array("2013-05-17".utf8))
		#expect(items["trkn"]?.dataType == 0)
		#expect(items["trkn"]?.value == [0, 0, 0, 8, 0, 13, 0, 0])
		#expect(items["disk"]?.value == [0, 0, 0, 1, 0, 2])
		#expect(items["rtng"]?.dataType == 21)
		#expect(items["rtng"]?.value == [1])
		#expect(items["covr"]?.dataType == 14)
		#expect(items["covr"]?.value == [UInt8](TestImages.png))
		#expect(items["cprt"] == nil)
		#expect(items["cpil"] == nil)
		#expect(items["----:com.apple.iTunes:ISRC"] == nil)
	}
	
	@Test func marksJPEGCover() async throws {
		var withCover = tags
		withCover.cover = TestImages.jpeg
		let items = Boxes.items(in: try await Self.write(Self.file(movieFirst: true), tags: withCover))
		#expect(items["covr"]?.dataType == 13)
	}
	
	@Test func replacesTagsAndKeepsOtherUserData() async throws {
		let otherUserData = Boxes.box("name", Array("Kept".utf8))
		let tagged = try await Self.write(Self.file(movieFirst: true, userData: otherUserData))
		var retitled = tags
		retitled.title = "Lose Yourself to Dance"
		let rewritten = try await Self.write(tagged, tags: retitled)
		
		#expect(Boxes.find(["moov", "udta"], in: rewritten).count == 1)
		#expect(Boxes.find(["moov", "udta", "meta"], in: rewritten).count == 1)
		#expect(Boxes.find(["moov", "udta", "name"], in: rewritten).count == 1)
		#expect(Boxes.items(in: rewritten)["©nam"]?.value == Array("Lose Yourself to Dance".utf8))
		#expect(Self.chunksAtOffsets(in: rewritten) == chunks)
		// Writing the same tags again gives the same file
		#expect(try await Self.write(rewritten, tags: retitled) == rewritten)
	}
	
	static func freeformItem(_ name: String, _ value: String) -> [UInt8] {
		Boxes.box("----", Boxes.fullBox("mean", Array("com.apple.iTunes".utf8)) + Boxes.fullBox("name", Array(name.utf8)) + Boxes.box("data", Boxes.uint32(1) + Boxes.uint32(0) + Array(value.utf8)))
	}
	
	/// Like `iTunSMPB`, which AAC needs for gapless playback, while the old title and ISRC are replaced
	@Test func keepsOtherItems() async throws {
		let oldTitle = Boxes.box("\u{A9}nam", Boxes.box("data", Boxes.uint32(1) + Boxes.uint32(0) + Array("Old".utf8)))
		let handler = Boxes.fullBox("hdlr", Boxes.uint32(0) + Array("mdirappl".utf8) + Array(repeating: 0, count: 9))
		let list = Self.freeformItem("iTunSMPB", " 00000000 00000840") + oldTitle + Self.freeformItem("ISRC", "OLD000000000")
		let meta = Boxes.fullBox("meta", handler + Boxes.box("ilst", list))
		var withISRC = tags
		withISRC.isrc = "USQX91300108"
		
		let tagged = try await Self.write(Self.file(movieFirst: true, userData: meta), tags: withISRC)
		let taggedList = try #require(Boxes.find(["moov", "udta", "meta", "ilst"], in: tagged).first)
		let types = Boxes.children(tagged, taggedList.contentStart..<taggedList.end).map(\.type)
		let items = Boxes.items(in: tagged)
		#expect(types.first == "----")
		#expect(types.filter { $0 == "©nam" }.count == 1)
		#expect(types.filter { $0 == "----" }.count == 2)
		#expect(items["©nam"]?.value == Array("Get Lucky".utf8))
		#expect(items["----:com.apple.iTunes:iTunSMPB"]?.value == Array(" 00000000 00000840".utf8))
		#expect(items["----:com.apple.iTunes:ISRC"]?.dataType == 1)
		#expect(items["----:com.apple.iTunes:ISRC"]?.value == Array("USQX91300108".utf8))
		#expect(Boxes.find(["moov", "udta", "meta", "hdlr"], in: tagged).count == 1)
		#expect(Self.chunksAtOffsets(in: tagged) == chunks)
	}
	
	@Test func movesAbsoluteFragmentOffsets() async throws {
		let movie = Boxes.box("moov", Boxes.box("mvex", Boxes.fullBox("trex", Array(repeating: 0, count: 20))))
		func fragment(baseOffset: UInt64) -> [UInt8] {
			// base-data-offset-present
			Boxes.box("moof", Boxes.box("traf", Boxes.fullBox("tfhd", flags: 0x000001, Boxes.uint32(1) + Boxes.uint64(baseOffset))))
		}
		let payload = Array("FRAGMENT".utf8)
		let baseOffset = UInt64(ftyp.count + movie.count + fragment(baseOffset: 0).count + 8)
		let original = ftyp + movie + fragment(baseOffset: baseOffset) + Boxes.box("mdat", payload)
		
		let tagged = try await Self.write(original)
		let header = try #require(Boxes.find(["moof", "traf", "tfhd"], in: tagged).first)
		let newOffset = Int(Boxes.number(tagged, at: header.contentStart + 8, byteCount: 8))
		#expect(Array(tagged[newOffset..<(newOffset + payload.count)]) == payload)
	}
	
	@Test func leavesRelativeFragmentsAlone() async throws {
		let movie = Boxes.box("moov", Boxes.box("mvex", Boxes.fullBox("trex", Array(repeating: 0, count: 20))))
		// default-base-is-moof, as Tidal's DASH segments have it
		let fragment = Boxes.box("moof", Boxes.box("traf", Boxes.fullBox("tfhd", flags: 0x020000, Boxes.uint32(1))))
		let mediaData = Boxes.box("mdat", Array("FRAGMENT".utf8))
		
		let tagged = try await Self.write(ftyp + movie + fragment + mediaData)
		#expect(Array(tagged.suffix(fragment.count + mediaData.count)) == fragment + mediaData)
	}
	
	/// A FLAC file, one without `moov`, one with `mfra`, and one with a box longer than the file
	nonisolated static func unsupportedFiles() -> [[UInt8]] {
		let flac: [UInt8] = Array("fLaC".utf8) + Array(repeating: 0, count: 40)
		let withoutMovie: [UInt8] = ftyp + Boxes.box("mdat", [1, 2, 3])
		let movie: [UInt8] = Boxes.box("moov", [])
		let withRandomAccess: [UInt8] = ftyp + movie + Boxes.box("mdat", []) + Boxes.box("mfra", [])
		let truncated: [UInt8] = ftyp + Boxes.uint32(100) + Array("moov".utf8)
		return [flac, withoutMovie, withRandomAccess, truncated]
	}
	
	@Test(arguments: unsupportedFiles())
	func rejectsUnsupportedFile(_ bytes: [UInt8]) async throws {
		let directory = try TemporaryDirectory()
		let url = directory.url.appendingPathComponent("track.m4a")
		try Data(bytes).write(to: url)
		
		await #expect(throws: (any Error).self) {
			try await MP4BoxTagWriter.write(MP4BoxTagWriter.items(for: tags), to: url)
		}
		#expect(try [UInt8](Data(contentsOf: url)) == bytes)
	}
}
