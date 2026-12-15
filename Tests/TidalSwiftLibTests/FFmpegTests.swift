//
//  FFmpegTests.swift
//  TidalSwiftLibTests
//

#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation
import Testing
@testable import TidalSwiftLib

/// Runs only where ffmpeg is installed
@Suite(.enabled(if: FFmpeg.executable != nil))
struct FFmpegTests {
	/// One second of a test picture with a tone, in a transport stream like Tidal's videos
	static func transportStream(at url: URL) async throws {
		let executable = try #require(FFmpeg.executable)
		try await FFmpeg.run(executable, arguments: [
			"-nostdin", "-loglevel", "error", "-y",
			"-f", "lavfi", "-i", "testsrc=duration=1:size=64x48:rate=10",
			"-f", "lavfi", "-i", "sine=duration=1",
			"-c:v", "libx264", "-c:a", "aac", "-f", "mpegts", url.path,
		])
	}
	
	@Test func makesTaggedMP4() async throws {
		let directory = try TemporaryDirectory()
		let stream = directory.url.appendingPathComponent("stream.ts")
		try await Self.transportStream(at: stream)
		let tags = VideoTags(title: "Around the World", artist: "Daft Punk", releaseDate: "1997-03-17", isExplicit: true, cover: TestImages.jpeg)
		
		let file = try #require(await FFmpeg.taggedMP4(fromTransportStream: stream, tags: tags, in: directory.url))
		#expect(file.pathExtension == "mp4")
		let bytes = try [UInt8](Data(contentsOf: file))
		let items = Boxes.items(in: bytes)
		#expect(items["©nam"]?.value == Array("Around the World".utf8))
		#expect(items["©ART"]?.value == Array("Daft Punk".utf8))
		#expect(items["©day"]?.value == Array("1997-03-17".utf8))
		#expect(items["rtng"]?.value == [1])
		#expect(items["covr"]?.dataType == 13)
		
		// Decodes to the end, which fails if the tags moved the audio or video data out of place
		let executable = try #require(FFmpeg.executable)
		try await FFmpeg.run(executable, arguments: ["-nostdin", "-v", "error", "-xerror", "-i", file.path, "-f", "null", "-"])
		
#if canImport(AVFoundation)
		let asset = AVURLAsset(url: file)
		#expect(try await asset.load(.tracks).count == 2)
		#expect(abs(try await asset.load(.duration).seconds - 1) < 0.2)
		let metadata = try await asset.load(.metadata)
		let title = metadata.first { $0.identifier == .iTunesMetadataSongName }
		#expect(try await title?.load(.stringValue) == "Around the World")
#endif
	}
	
	@Test func keepsNothingFromBrokenStream() async throws {
		let directory = try TemporaryDirectory()
		let stream = directory.url.appendingPathComponent("stream.ts")
		try Data("not a transport stream".utf8).write(to: stream)
		
		#expect(await FFmpeg.taggedMP4(fromTransportStream: stream, tags: nil, in: directory.url) == nil)
		#expect(try FileManager.default.contentsOfDirectory(atPath: directory.url.path) == ["stream.ts"])
	}
}
