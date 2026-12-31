//
//  DownloadTests.swift
//  TidalSwiftLibTests
//

// Elsewhere, URLSession doesn't load the file URLs that take the place of Tidal's streams
#if canImport(Darwin)
import Foundation
import Testing
@testable import TidalSwiftLib

/// Downloads tracks whose streams are local files
@MainActor
struct DownloadTests {
	let fake = FakeTransport()
	let session: Session
	let directory: TemporaryDirectory
	let destination: URL
	
	init() throws {
		directory = try TemporaryDirectory()
		destination = directory.url.appendingPathComponent("Downloads", isDirectory: true)
		session = Session(config: Config(accessToken: "token", refreshToken: "refresh", clientID: "client"), keychainService: "de.melgu.TidalSwiftLib.unit-tests")
		session.countryCode = "DE"
		session.userId = 1
		session.transport = fake.transport
		
		let stream = directory.url.appendingPathComponent("stream.flac")
		try FLACTagWriterTests.flacFile([FLACTagWriterTests.streamInfo]).write(to: stream)
		let manifest = Data(#"{"codecs":"flac","encryptionType":"NONE","urls":["\#(stream.absoluteString)"]}"#.utf8).base64EncodedString()
		let playbackInfo = #"{"audioMode":"STEREO","audioQuality":"LOSSLESS","manifestMimeType":"application/vnd.tidal.bts","manifest":"\#(manifest)"}"#
		fake.answer { request in
			guard request.url?.path.hasSuffix("/playbackinfopostpaywall") == true else { return nil }
			return FakeTransport.Answer(statusCode: 200, body: playbackInfo)
		}
	}
	
	var options: DownloadOptions {
		DownloadOptions(audioQuality: .high, preferDolbyAtmos: false, destination: destination, existingFiles: .skip)
	}
	
	static func track(_ id: Int, title: String) throws -> Track {
		let json = """
			{"id":\(id),"title":"\(title)","duration":1,"replayGain":0,"allowStreaming":true,"streamReady":true,"trackNumber":1,"volumeNumber":1,\
			"popularity":0,"url":"https://tidal.com/track/\(id)","editable":false,"explicit":false,"isrc":"ISRC\(id)",\
			"artists":[{"id":1,"name":"Artist"}],"album":{"id":1,"title":"Album"}}
			"""
		return try JSONDecoder.custom.decode(Track.self, from: Data(json.utf8))
	}
	
	/// Files in the destination, including hidden ones that would be left over
	func files(in folder: String = "") throws -> [String] {
		try FileManager.default.contentsOfDirectory(atPath: destination.appendingPathComponent(folder).path).sorted()
	}
	
	func contains(_ text: String, file: URL) throws -> Bool {
		try Data(contentsOf: file).range(of: Data(text.utf8)) != nil
	}
	
	@Test func storesATaggedTrack() async throws {
		try await session.helpers.download.download(track: Self.track(1, title: "Song"), options: options)
		#expect(try files() == ["1 Song - Artist.flac"])
		#expect(try contains("ISRC1", file: destination.appendingPathComponent("1 Song - Artist.flac")))
	}
	
	@Test func skipsExistingFilesUnlessReplaced() async throws {
		let folder = destination.appendingPathComponent("Mix")
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		// The second track with the name, so its file has a number
		let existingFile = folder.appendingPathComponent("1 Song - Artist (2).flac")
		try Data("existing".utf8).write(to: existingFile)
		let tracks = [try Self.track(1, title: "Song"), try Self.track(2, title: "Song")]
		
		let result = await session.helpers.download.download(tracks: tracks, parentFolder: "Mix", options: options)
		#expect(result.downloadedTracks == 1)
		#expect(result.skippedTracks.map(\.track.id) == [2])
		#expect(result.failures.isEmpty)
		#expect(try Data(contentsOf: existingFile) == Data("existing".utf8))
		
		let replaced = await session.helpers.download.replace(result.skippedTracks, options: options)
		#expect(replaced.downloadedTracks == 1)
		#expect(replaced.skippedTracks.isEmpty)
		#expect(try contains("ISRC2", file: existingFile))
		#expect(try files(in: "Mix") == ["1 Song - Artist (2).flac", "1 Song - Artist.flac"])
	}
	
	@Test func keepsTheExistingFileWhenReplacingFails() async throws {
		try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
		let existingFile = destination.appendingPathComponent("1 Song - Artist.flac")
		try Data("existing".utf8).write(to: existingFile)
		try FileManager.default.removeItem(at: directory.url.appendingPathComponent("stream.flac"))
		
		var options = options
		options.existingFiles = .overwrite
		await #expect(throws: DownloadError.self) {
			try await session.helpers.download.download(track: Self.track(1, title: "Song"), options: options)
		}
		#expect(try Data(contentsOf: existingFile) == Data("existing".utf8))
		#expect(try files() == ["1 Song - Artist.flac"])
	}
	
	@Test func numbersSharedNamesByID() {
		#expect(Download.uniqueNames([3: "Song", 1: "song", 2: "Other"]) == [1: "song", 2: "Other", 3: "Song (2)"])
		#expect(Download.uniqueNames([1: "Song", 2: "Song (2)", 3: "Song"]) == [1: "Song", 2: "Song (2)", 3: "Song (3)"])
	}
	
	@Test func keepsTracksWithTheSameNameApart() async throws {
		let first = try Self.track(1, title: "Song")
		let second = try Self.track(2, title: "Song")
		// The first one is in the list twice
		let result = await session.helpers.download.download(tracks: [second, first, first], parentFolder: "Mix", options: options)
		#expect(result.downloadedTracks == 2)
		#expect(try files(in: "Mix") == ["1 Song - Artist (2).flac", "1 Song - Artist.flac"])
		#expect(try contains("ISRC1", file: destination.appendingPathComponent("Mix/1 Song - Artist.flac")))
		#expect(try contains("ISRC2", file: destination.appendingPathComponent("Mix/1 Song - Artist (2).flac")))
	}
}
#endif
