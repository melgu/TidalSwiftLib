//
//  FFmpeg.swift
//  TidalSwiftLib
//
//  Created by Melvin Gundlach on 15.12.26.
//  Copyright © 2026 Melvin Gundlach. All rights reserved.
//

import Foundation
#if canImport(OSLog)
import OSLog
#endif

nonisolated private let logger = Logger(category: "FFmpeg")

/// Puts a video's transport stream into an MP4 file with ffmpeg, for platforms without AVFoundation
///
/// It runs where processes can be started, which includes macOS, so the tests use it there too.
nonisolated enum FFmpeg {
	struct Failure: Error, CustomStringConvertible {
		let status: Int32
		let message: String
		
		var description: String {
			"ffmpeg exited with status \(status): \(message)"
		}
	}
	
	/// The first `ffmpeg` in the folders of `PATH`
	static let executable: URL? = {
#if os(macOS) || os(Linux) || os(Windows)
#if os(Windows)
		let (separator, name): (Character, String) = (";", "ffmpeg.exe")
		// Windows treats variable names case-insensitively and usually calls it Path
		let path = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "PATH" }?.value
#else
		let (separator, name): (Character, String) = (":", "ffmpeg")
		let path = ProcessInfo.processInfo.environment["PATH"]
#endif
		let folders = path?.split(separator: separator) ?? []
		return folders
			.map { URL(filePath: String($0), directoryHint: .isDirectory).appending(path: name, directoryHint: .notDirectory) }
			.first { FileManager.default.isExecutableFile(atPath: $0.path) }
#else
		return nil
#endif
	}()
	
	/// The stream as an MP4 file in `directory`, with the tags written into it
	///
	/// Returns nil without ffmpeg, or when it fails, so the caller can keep the stream as it is.
	/// A file it couldn't tag is returned without tags.
	static func taggedMP4(fromTransportStream stream: URL, tags: VideoTags?, in directory: URL) async -> URL? {
		guard let executable else {
			return nil
		}
		let output = directory.appendingPathComponent("remuxed.mp4")
		do {
			// Video and audio only, as an MP4 file can't hold the ID3 data streams a transport stream may have.
			// The index goes in front, so players can start right away.
			try await run(executable, arguments: [
				"-nostdin", "-hide_banner", "-loglevel", "error", "-y",
				"-i", stream.path,
				"-map", "0:v", "-map", "0:a?", "-c", "copy",
				"-movflags", "+faststart", "-f", "mp4", output.path,
			])
		} catch {
			logger.error("Couldn't make an MP4 file from the video: \(String(describing: error), privacy: .public)")
			try? FileManager.default.removeItem(at: output)
			return nil
		}
		if let tags {
			do {
				try await MP4BoxTagWriter.write(MP4BoxTagWriter.items(for: tags), to: output)
			} catch {
				logger.error("Couldn't tag the video: \(String(describing: error), privacy: .public)")
			}
		}
		return output
	}
	
	/// Runs ffmpeg and waits for it, throwing with its error output if it fails
	@concurrent
	static func run(_ executable: URL, arguments: [String]) async throws {
#if os(macOS) || os(Linux) || os(Windows)
		// A file instead of a pipe, which would block ffmpeg once its buffer is full
		let errorURL = FileManager.default.temporaryDirectory.appendingPathComponent("ffmpeg-\(UUID().uuidString).log")
		FileManager.default.createFile(atPath: errorURL.path, contents: nil)
		defer { try? FileManager.default.removeItem(at: errorURL) }
		let errorOutput = try FileHandle(forWritingTo: errorURL)
		defer { try? errorOutput.close() }
		
		let process = Process()
		process.executableURL = executable
		process.arguments = arguments
		process.standardInput = FileHandle.nullDevice
		process.standardOutput = FileHandle.nullDevice
		process.standardError = errorOutput
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			process.terminationHandler = { _ in
				continuation.resume()
			}
			do {
				try process.run()
			} catch {
				continuation.resume(throwing: error)
			}
		}
		guard process.terminationStatus == 0 else {
			let message = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
			throw Failure(status: process.terminationStatus, message: message.trimmingCharacters(in: .whitespacesAndNewlines))
		}
#endif
	}
}
