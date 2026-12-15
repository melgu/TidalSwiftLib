//
//  TagWriterTests.swift
//  TidalSwiftLibTests
//

#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation
import Testing
@testable import TidalSwiftLib

/// A temporary directory, removed again when the test ends
final class TemporaryDirectory {
	let url: URL
	
	init() throws {
		url = FileManager.default.temporaryDirectory.appendingPathComponent("TidalSwiftLibTests-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
	}
	
	deinit {
		try? FileManager.default.removeItem(at: url)
	}
}

private let tags = AudioTags(
	title: "Get Lucky (Radio Edit)",
	artist: "Daft Punk, Pharrell Williams",
	album: "Random Access Memories",
	albumArtist: "Daft Punk",
	trackNumber: 8,
	trackTotal: 13,
	discNumber: 1,
	discTotal: 1,
	releaseDate: "2013-05-17",
	copyright: "℗ 2013 Daft Life",
	isrc: "USQX91300108",
	isCompilation: false,
	isExplicit: true,
	cover: nil
)

/// Images that need no ImageIO to make them
nonisolated enum TestImages {
	/// A red 2×3 RGB PNG
	static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAADCAIAAAA2iEnWAAAAEElEQVR4nGP4z8AARAwoFABE0AX7pM/egAAAAABJRU5ErkJggg==")!
	/// A 4×5 RGBA PNG
	static let pngWithAlpha = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAFCAYAAABirU3bAAAAEUlEQVR4nGNgYPjfgIopFwAA30kd7ZA2FFIAAAAASUVORK5CYII=")!
	/// A 5×7 baseline JPEG, with JFIF, Exif and Photoshop segments before the frame
	static let jpeg = Data(base64Encoded: "/9j/4AAQSkZJRgABAQAASABIAAD/4QBMRXhpZgAATU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAA6ABAAMAAAABAAEAAKACAAQAAAABAAAABaADAAQAAAABAAAABwAAAAD/7QA4UGhvdG9zaG9wIDMuMAA4QklNBAQAAAAAAAA4QklNBCUAAAAAABDUHYzZjwCyBOmACZjs+EJ+/8AAEQgABwAFAwEiAAIRAQMRAf/EAB8AAAEFAQEBAQEBAAAAAAAAAAABAgMEBQYHCAkKC//EALUQAAIBAwMCBAMFBQQEAAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk5ebn6Onq8fLz9PX29/j5+v/EAB8BAAMBAQEBAQEBAQEAAAAAAAABAgMEBQYHCAkKC//EALURAAIBAgQEAwQHBQQEAAECdwABAgMRBAUhMQYSQVEHYXETIjKBCBRCkaGxwQkjM1LwFWJy0QoWJDThJfEXGBkaJicoKSo1Njc4OTpDREVGR0hJSlNUVVZXWFlaY2RlZmdoaWpzdHV2d3h5eoKDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uLj5OXm5+jp6vLz9PX29/j5+v/bAEMAAgICAgICAwICAwUDAwMFBgUFBQUGCAYGBgYGCAoICAgICAgKCgoKCgoKCgwMDAwMDA4ODg4ODw8PDw8PDw8PD//bAEMBAgICBAQEBwQEBxALCQsQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEP/dAAQAAf/aAAwDAQACEQMRAD8A+L6KKK/lM/38P//Z")!
}

// MARK: - FLAC

struct FLACTagWriterTests {
	struct Block: Equatable {
		var type: UInt8
		var body: Data
	}
	
	static let streamInfo = Block(type: 0, body: Data((0..<34).map { UInt8($0) }))
	static let seekTable = Block(type: 3, body: Data(repeating: 0xAB, count: 18))
	static let audioFrames = Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
	
	/// `fLaC`, the given blocks and fake audio frames, which the writer copies without looking at them
	static func flacFile(_ blocks: [Block]) -> Data {
		var data = Data("fLaC".utf8)
		for (index, block) in blocks.enumerated() {
			data.append((index == blocks.count - 1 ? 0x80 : 0) | block.type)
			let length = UInt32(block.body.count)
			data.append(contentsOf: [UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)])
			data.append(block.body)
		}
		data.append(audioFrames)
		return data
	}
	
	/// The metadata blocks and the audio frames after them
	static func parse(_ data: Data) throws -> (blocks: [Block], audio: Data) {
		let bytes = [UInt8](data)
		try #require(bytes.count >= 4 && Data(bytes[0..<4]) == Data("fLaC".utf8))
		var offset = 4
		var blocks: [Block] = []
		var isLast = false
		while !isLast {
			try #require(offset + 4 <= bytes.count)
			isLast = bytes[offset] & 0x80 != 0
			let length = bytes[(offset + 1)...(offset + 3)].reduce(0) { $0 << 8 | Int($1) }
			try #require(offset + 4 + length <= bytes.count)
			blocks.append(Block(type: bytes[offset] & 0x7F, body: Data(bytes[(offset + 4)..<(offset + 4 + length)])))
			offset += 4 + length
		}
		return (blocks, Data(bytes[offset...]))
	}
	
	/// The vendor string and comments of a Vorbis comment block
	static func vorbisComment(_ body: Data) throws -> (vendor: String, comments: [String]) {
		let bytes = [UInt8](body)
		var offset = 0
		func readLength() throws -> Int {
			try #require(offset + 4 <= bytes.count)
			defer { offset += 4 }
			return bytes[offset..<(offset + 4)].reversed().reduce(0) { $0 << 8 | Int($1) }
		}
		func readString() throws -> String {
			let length = try readLength()
			try #require(offset + length <= bytes.count)
			defer { offset += length }
			return try #require(String(data: Data(bytes[offset..<(offset + length)]), encoding: .utf8))
		}
		let vendor = try readString()
		let count = try readLength()
		let comments = try (0..<count).map { _ in try readString() }
		#expect(offset == bytes.count)
		return (vendor, comments)
	}
	
	func write(_ tags: AudioTags, toFileWith blocks: [Block], in directory: TemporaryDirectory) async throws -> Data {
		let url = directory.url.appendingPathComponent("track.flac")
		try Self.flacFile(blocks).write(to: url)
		try await FLACTagWriter.write(tags, to: url)
		return try Data(contentsOf: url)
	}
	
	@Test func writesVorbisComment() async throws {
		let directory = try TemporaryDirectory()
		let (blocks, audio) = try Self.parse(await write(tags, toFileWith: [Self.streamInfo, Self.seekTable], in: directory))
		
		#expect(blocks.map(\.type) == [0, 3, 4, 1])
		#expect(blocks[0] == Self.streamInfo)
		#expect(blocks[1] == Self.seekTable)
		#expect(blocks[3].body == Data(count: 8192))
		#expect(audio == Self.audioFrames)
		
		let comment = try Self.vorbisComment(blocks[2].body)
		#expect(comment.vendor == "TidalSwift")
		#expect(comment.comments == [
			"TITLE=Get Lucky (Radio Edit)",
			"ARTIST=Daft Punk, Pharrell Williams",
			"ALBUM=Random Access Memories",
			"ALBUMARTIST=Daft Punk",
			"TRACKNUMBER=8",
			"TRACKTOTAL=13",
			"DISCNUMBER=1",
			"DISCTOTAL=1",
			"DATE=2013-05-17",
			"COPYRIGHT=℗ 2013 Daft Life",
			"ISRC=USQX91300108",
			"ITUNESADVISORY=1",
		])
	}
	
	@Test func leavesOutMissingTags() async throws {
		var sparse = tags
		sparse.artist = nil
		sparse.albumArtist = ""
		sparse.trackTotal = nil
		sparse.discTotal = nil
		sparse.releaseDate = nil
		sparse.copyright = nil
		sparse.isrc = nil
		sparse.isExplicit = false
		sparse.isCompilation = true
		
		let directory = try TemporaryDirectory()
		let (blocks, _) = try Self.parse(await write(sparse, toFileWith: [Self.streamInfo], in: directory))
		let comment = try Self.vorbisComment(try #require(blocks.first { $0.type == 4 }).body)
		
		#expect(comment.comments == [
			"TITLE=Get Lucky (Radio Edit)",
			"ALBUM=Random Access Memories",
			"TRACKNUMBER=8",
			"DISCNUMBER=1",
			"COMPILATION=1",
		])
	}
	
	@Test func replacesExistingTagsPictureAndPadding() async throws {
		let oldBlocks = [
			Self.streamInfo,
			Block(type: 4, body: Data("old comment".utf8)),
			Block(type: 6, body: Data("old picture".utf8)),
			Self.seekTable,
			Block(type: 1, body: Data(count: 100)),
			Block(type: 2, body: Data("application".utf8)),
		]
		let directory = try TemporaryDirectory()
		let (blocks, audio) = try Self.parse(await write(tags, toFileWith: oldBlocks, in: directory))
		
		#expect(blocks.map(\.type) == [0, 3, 2, 4, 1])
		#expect(blocks[2].body == Data("application".utf8))
		#expect(audio == Self.audioFrames)
	}
	
	@Test func rewritingKeepsOneSetOfTags() async throws {
		let directory = try TemporaryDirectory()
		let url = directory.url.appendingPathComponent("track.flac")
		try Self.flacFile([Self.streamInfo]).write(to: url)
		try await FLACTagWriter.write(tags, to: url)
		let once = try Data(contentsOf: url)
		try await FLACTagWriter.write(tags, to: url)
		
		#expect(try Data(contentsOf: url) == once)
	}
	
	@Test func writesPicture() async throws {
		var withCover = tags
		let cover = TestImages.png
		withCover.cover = cover
		
		let directory = try TemporaryDirectory()
		let (blocks, _) = try Self.parse(await write(withCover, toFileWith: [Self.streamInfo], in: directory))
		#expect(blocks.map(\.type) == [0, 4, 6, 1])
		
		let picture = [UInt8](blocks[2].body)
		func uint32(at offset: Int) -> Int {
			picture[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) }
		}
		let mime = "image/png"
		#expect(uint32(at: 0) == 3)
		#expect(uint32(at: 4) == mime.utf8.count)
		#expect(Data(picture[8..<(8 + mime.utf8.count)]) == Data(mime.utf8))
		let fields = 8 + mime.utf8.count
		#expect(uint32(at: fields) == 0)
		#expect(uint32(at: fields + 4) == 2)
		#expect(uint32(at: fields + 8) == 3)
		#expect(uint32(at: fields + 16) == 0)
		#expect(uint32(at: fields + 20) == cover.count)
		#expect(Data(picture[(fields + 24)...]) == cover)
	}
	
	@Test func skipsUnreadableCover() async throws {
		var withCover = tags
		withCover.cover = Data("not an image".utf8)
		
		let directory = try TemporaryDirectory()
		let (blocks, _) = try Self.parse(await write(withCover, toFileWith: [Self.streamInfo], in: directory))
		#expect(blocks.map(\.type) == [0, 4, 1])
	}
	
	@Test(arguments: [
		Data("OggS".utf8) + Data(count: 100),
		Data("fLa".utf8),
		Data("fLaC".utf8) + Data([0x80, 0x00, 0x00, 0x22]) + Data(count: 10),
		Data("fLaC".utf8) + Data([0x00, 0x00, 0x00, 0x22]) + Data(count: 34),
	])
	func rejectsInvalidFile(_ data: Data) async throws {
		let directory = try TemporaryDirectory()
		let url = directory.url.appendingPathComponent("track.flac")
		try data.write(to: url)
		
		await #expect(throws: (any Error).self) {
			try await FLACTagWriter.write(tags, to: url)
		}
		#expect(try Data(contentsOf: url) == data)
	}
}

// MARK: - MP4

#if canImport(AVFoundation)
struct MP4TagWriterTests {
	/// The AVFoundation export used on Apple's platforms, and the box writer used elsewhere, which AVFoundation checks here
	enum Writer: CaseIterable {
		case avFoundation
		case boxes
		
		func write(_ tags: AudioTags, to url: URL) async throws {
			switch self {
			case .avFoundation:
				try await MP4TagWriter.write(tags, to: url)
			case .boxes:
				try await MP4BoxTagWriter.write(MP4BoxTagWriter.items(for: tags), to: url)
			}
		}
	}
	
	/// One second of silent AAC in an M4A container
	static func silentM4A(at url: URL) throws {
		let settings: [String: Any] = [
			AVFormatIDKey: kAudioFormatMPEG4AAC,
			AVSampleRateKey: 44100,
			AVNumberOfChannelsKey: 2,
		]
		let file = try AVAudioFile(forWriting: url, settings: settings)
		let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100))
		buffer.frameLength = 44100
		try file.write(from: buffer)
	}
	
	/// Two seconds of a sine sweep in AAC, so misplaced audio data decodes differently
	static func toneM4A(at url: URL) throws {
		let settings: [String: Any] = [
			AVFormatIDKey: kAudioFormatMPEG4AAC,
			AVSampleRateKey: 44100,
			AVNumberOfChannelsKey: 1,
		]
		let file = try AVAudioFile(forWriting: url, settings: settings)
		let frameCount = 88200
		let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frameCount)))
		buffer.frameLength = AVAudioFrameCount(frameCount)
		let samples = try #require(buffer.floatChannelData?[0])
		for index in 0..<frameCount {
			let time = Float(index) / 44100
			samples[index] = 0.5 * sin(2 * .pi * (220 + 220 * time) * time)
		}
		try file.write(from: buffer)
	}
	
	/// The same audio with the `moov` box in front of the audio data, as Tidal's Dolby Atmos files have it
	static func fastStartCopy(of url: URL, to outputURL: URL) async throws {
		let exportSession = try #require(AVAssetExportSession(asset: AVURLAsset(url: url), presetName: AVAssetExportPresetPassthrough))
		exportSession.shouldOptimizeForNetworkUse = true
		try await exportSession.export(to: outputURL, as: .m4a)
	}
	
	static func decodedSamples(of url: URL) throws -> [Float] {
		let file = try AVAudioFile(forReading: url)
		let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
		try file.read(into: buffer)
		let samples = try #require(buffer.floatChannelData?[0])
		return Array(UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)))
	}
	
	static func metadata(of url: URL) async throws -> [AVMetadataIdentifier: AVMetadataItem] {
		let items = try await AVURLAsset(url: url).load(.metadata)
		return Dictionary(items.compactMap { item in item.identifier.map { ($0, item) } }) { first, _ in first }
	}
	
	@Test(arguments: Writer.allCases)
	func writesITunesMetadata(writer: Writer) async throws {
		var withCover = tags
		withCover.isCompilation = true
		withCover.cover = TestImages.png
		
		let directory = try TemporaryDirectory()
		let url = directory.url.appendingPathComponent("track.m4a")
		try Self.silentM4A(at: url)
		try await writer.write(withCover, to: url)
		let metadata = try await Self.metadata(of: url)
		
		func string(_ identifier: AVMetadataIdentifier) async throws -> String? {
			try await metadata[identifier]?.load(.stringValue)
		}
		#expect(try await string(.iTunesMetadataSongName) == "Get Lucky (Radio Edit)")
		#expect(try await string(.iTunesMetadataArtist) == "Daft Punk, Pharrell Williams")
		#expect(try await string(.iTunesMetadataAlbum) == "Random Access Memories")
		#expect(try await string(.iTunesMetadataAlbumArtist) == "Daft Punk")
		#expect(try await string(.iTunesMetadataReleaseDate) == "2013-05-17")
		#expect(try await string(.iTunesMetadataCopyright) == "℗ 2013 Daft Life")
		#expect(try await string(MP4TagWriter.isrcIdentifier) == "USQX91300108")
		
		let trackNumber = try await metadata[.iTunesMetadataTrackNumber]?.load(.dataValue)
		#expect(trackNumber == Data([0, 0, 0, 8, 0, 13, 0, 0]))
		let discNumber = try await metadata[.iTunesMetadataDiscNumber]?.load(.dataValue)
		#expect(discNumber == Data([0, 0, 0, 1, 0, 1]))
		
		#expect(try await metadata[.iTunesMetadataDiscCompilation]?.load(.numberValue) == 1)
		#expect(try await metadata[.iTunesMetadataContentRating]?.load(.numberValue) == 1)
		#expect(try await metadata[.iTunesMetadataCoverArt]?.load(.dataValue) == withCover.cover)
		
		let duration = try await AVURLAsset(url: url).load(.duration)
		#expect(abs(duration.seconds - 1) < 0.1)
	}
	
	@Test(arguments: Writer.allCases)
	func leavesOutMissingTags(writer: Writer) async throws {
		var sparse = tags
		sparse.artist = nil
		sparse.albumArtist = ""
		sparse.copyright = nil
		sparse.isrc = ""
		sparse.isExplicit = false
		
		let directory = try TemporaryDirectory()
		let url = directory.url.appendingPathComponent("track.m4a")
		try Self.silentM4A(at: url)
		try await writer.write(sparse, to: url)
		let metadata = try await Self.metadata(of: url)
		
		#expect(metadata[.iTunesMetadataArtist] == nil)
		#expect(metadata[.iTunesMetadataAlbumArtist] == nil)
		#expect(metadata[.iTunesMetadataCopyright] == nil)
		#expect(metadata[MP4TagWriter.isrcIdentifier] == nil)
		#expect(metadata[.iTunesMetadataContentRating] == nil)
		#expect(metadata[.iTunesMetadataDiscCompilation] == nil)
		#expect(metadata[.iTunesMetadataCoverArt] == nil)
		#expect(metadata[.iTunesMetadataSongName] != nil)
	}
	
	@Test(arguments: Writer.allCases)
	func rewritingKeepsOneISRC(writer: Writer) async throws {
		var retagged = tags
		retagged.isrc = "GBDUW0000059"
		
		let directory = try TemporaryDirectory()
		let url = directory.url.appendingPathComponent("track.m4a")
		try Self.silentM4A(at: url)
		try await writer.write(tags, to: url)
		try await writer.write(retagged, to: url)
		let items = try await AVURLAsset(url: url).load(.metadata).filter { $0.identifier == MP4TagWriter.isrcIdentifier }
		
		#expect(items.count == 1)
		#expect(try await items.first?.load(.stringValue) == "GBDUW0000059")
	}
	
	/// With the `moov` box behind the audio data, as AVAudioFile writes it, and in front of it, where its chunk offsets move
	@Test(arguments: [false, true])
	func boxWriterKeepsAudio(fastStart: Bool) async throws {
		var withCover = tags
		withCover.cover = TestImages.jpeg
		
		let directory = try TemporaryDirectory()
		var url = directory.url.appendingPathComponent("tone.m4a")
		try Self.toneM4A(at: url)
		if fastStart {
			let fastStartURL = directory.url.appendingPathComponent("fast-start.m4a")
			try await Self.fastStartCopy(of: url, to: fastStartURL)
			url = fastStartURL
		}
		let original = try Self.decodedSamples(of: url)
		let originalDuration = try await AVURLAsset(url: url).load(.duration)
		
		try await Writer.boxes.write(withCover, to: url)
		// Twice, as the second write replaces the tags of the first one and moves the offsets back and forth
		try await Writer.boxes.write(tags, to: url)
		
		#expect(try Self.decodedSamples(of: url) == original)
		#expect(try await AVURLAsset(url: url).load(.duration) == originalDuration)
		let metadata = try await Self.metadata(of: url)
		#expect(try await metadata[.iTunesMetadataSongName]?.load(.stringValue) == tags.title)
		#expect(metadata[.iTunesMetadataCoverArt] == nil)
	}
}
#endif
