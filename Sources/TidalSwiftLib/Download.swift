//
//  Download.swift
//  TidalSwiftLib
//
//  Created by Melvin Gundlach on 01.08.20.
//  Copyright © 2020 Melvin Gundlach. All rights reserved.
//

import Foundation
import Observation
#if canImport(OSLog)
import OSLog
#endif

private let logger = Logger(category: "Download")

@Observable
public final class DownloadStatus {
	public private(set) var tasks: [DownloadTask] = []
	
	public func startTask(title: String) -> DownloadTask {
		let task = DownloadTask(title: title)
		tasks.append(task)
		return task
	}
	
	public func finishTask(_ task: DownloadTask) {
		tasks.removeAll { $0 === task }
	}
}

@Observable
public final class DownloadTask: Identifiable {
	/// Position of the item being worked on within its parent, e.g. the third of twelve tracks
	public struct Step {
		public let title: String
		public let index: Int
		public let count: Int
		
		public init(title: String, index: Int, count: Int) {
			self.title = title
			self.index = index
			self.count = count
		}
	}
	
	public let title: String
	/// Only set for downloads spanning several albums
	public var album: Step?
	public var track: Step?
	public var video: Step?
	/// How much of the current video is downloaded, as tracks are quick enough without
	public var progress: Double?
	
	init(title: String) {
		self.title = title
	}
}

public enum DownloadError: LocalizedError {
	/// Tidal didn't provide a stream, e.g. because the item isn't available in the account's country
	case streamUnavailable
	/// The tracks or albums to download couldn't be loaded
	case contentsUnavailable
	/// Downloading or writing the file failed
	case transfer(underlying: Error)
	
	public var errorDescription: String? {
		switch self {
		case .streamUnavailable:
			"No stream available"
		case .contentsUnavailable:
			"Couldn't load the contents"
		case .transfer(let underlying):
			"Download failed: \(underlying.localizedDescription)"
		}
	}
}

/// Outcome of downloading a single track or video
public enum DownloadOutcome {
	case downloaded(URL)
	/// The file existed and was kept, see ``DownloadOptions/existingFiles``
	case skipped(URL)
}

/// Outcome of downloading several tracks, which continues past failed ones
public struct DownloadResult {
	public enum Item {
		case track(Track)
		case album(Album)
		case artist(Artist)
		case playlist(Playlist)
	}
	
	public struct Failure {
		public let item: Item
		public let error: DownloadError
	}
	
	/// A track whose file existed and was kept
	public struct SkippedTrack {
		public let track: Track
		public let file: URL
	}
	
	public fileprivate(set) var downloadedTracks = 0
	/// Can be downloaded after all with ``Download/replace(_:options:)``
	public fileprivate(set) var skippedTracks: [SkippedTrack] = []
	public fileprivate(set) var failures: [Failure] = []
	
	fileprivate mutating func append(_ other: DownloadResult) {
		downloadedTracks += other.downloadedTracks
		skippedTracks += other.skippedTracks
		failures += other.failures
	}
}

public struct DownloadOptions {
	/// What happens to files that exist where a download would be stored
	///
	/// Only the name and extension count, so a file is kept even if its quality differs from the requested one.
	public enum ExistingFiles: Sendable {
		case skip
		case overwrite
	}
	
	public var audioQuality: AudioQuality
	/// Downloads Dolby Atmos instead of stereo for tracks that have both
	public var preferDolbyAtmos: Bool
	/// Folder downloads are put in. Albums, artists and playlists get a subfolder.
	public var destination: URL
	public var existingFiles: ExistingFiles
	
	public init(audioQuality: AudioQuality, preferDolbyAtmos: Bool, destination: URL, existingFiles: ExistingFiles) {
		self.audioQuality = audioQuality
		self.preferDolbyAtmos = preferDolbyAtmos
		self.destination = destination
		self.existingFiles = existingFiles
	}
}

public class Download {
	private unowned let session: Session
	private unowned let metadata: Metadata
	private let downloadStatus: DownloadStatus
	
	init(session: Session, metadata: Metadata, downloadStatus: DownloadStatus) {
		self.session = session
		self.metadata = metadata
		self.downloadStatus = downloadStatus
	}
	
	private func formFileName(_ track: Track) -> String {
		var title = track.title
		if let version = track.version {
			title += " (\(version))"
		}
		return "\(track.trackNumber) \(title) - \(track.artists.formArtistString())"
	}
	
	private func formFileName(_ video: Video) -> String {
		"\(video.trackNumber) \(video.title) - \(video.artists.formArtistString())"
	}
	
	private func formFolderName(_ album: Album) -> String {
		let artistString = album.artists != nil ? "\(album.artists!.formArtistString()) - " : ""
		return artistString + album.title
	}
	
	/// Path of a file within the destination, without its extension. The name has to be safe for the file system.
	private func path(in destination: URL, parentFolder: String, name: String) -> URL {
		var path = destination
		if !parentFolder.isEmpty {
			path.appendPathComponent(parentFolder)
		}
		path.appendPathComponent(name)
		return path
	}
	
	/// Adds a number to names that several items of a folder share, e.g. the first tracks of two albums in a playlist
	///
	/// The numbers follow the IDs instead of the items' order, so a reordered playlist keeps its file names.
	/// Names that only differ in case count as the same, as they do for the file systems of macOS and Windows.
	///
	/// - Parameter names: The names by the items' IDs
	static func uniqueNames(_ names: [Int: String]) -> [Int: String] {
		var usedNames: Set<String> = []
		var result: [Int: String] = [:]
		for (id, name) in names.sorted(by: { $0.key < $1.key }) {
			var uniqueName = name
			var number = 2
			while !usedNames.insert(uniqueName.lowercased()).inserted {
				uniqueName = "\(name) (\(number))"
				number += 1
			}
			result[id] = uniqueName
		}
		return result
	}
	
	/// The items without repeated ones, which would only be downloaded to the same file again
	private func withoutDuplicates<Item: Identifiable>(_ items: [Item]) -> [Item] {
		var ids: Set<Item.ID> = []
		return items.filter { ids.insert($0.id).inserted }
	}
	
	/// A name to use as a single file or folder name
	///
	/// Slashes would create folders and are replaced with colons, which Finder shows as slashes.
	/// Windows forbids more characters, names that end with a dot or a space, and device names like `CON` or `AUX`, also with an extension.
	private func fileSystemName(_ name: String) -> String {
#if os(Windows)
		let forbidden: Set<Character> = ["<", ">", ":", "\"", "/", "\\", "|", "?", "*"]
		var result = String(name.map { forbidden.contains($0) || $0.asciiValue.map { $0 < 0x20 } == true ? "_" : $0 })
		while let last = result.last, last == "." || last == " " {
			result.removeLast()
		}
		let deviceNames = Set(["CON", "PRN", "AUX", "NUL"] + (1...9).flatMap { ["COM\($0)", "LPT\($0)"] })
		let stem = result.prefix { $0 != "." }.trimmingCharacters(in: .whitespaces).uppercased()
		if result.isEmpty || deviceNames.contains(stem) {
			result = "_" + result
		}
		return result
#else
		name.replacingOccurrences(of: "/", with: ":")
#endif
	}
	
	@discardableResult
	public func download(track: Track, parentFolder: String = "", options: DownloadOptions) async throws(DownloadError) -> DownloadOutcome {
		let task = downloadStatus.startTask(title: "\(track.title) – \(track.artists.formArtistString())")
		defer { downloadStatus.finishTask(task) }
		
		let path = path(in: options.destination, parentFolder: parentFolder, name: fileSystemName(formFileName(track)))
		return try await downloadTrack(track, to: path, options: options)
	}
	
	/// - Parameter pathWithoutExtension: The stream decides on the extension
	private func downloadTrack(_ track: Track, to pathWithoutExtension: URL, options: DownloadOptions) async throws(DownloadError) -> DownloadOutcome {
		guard let stream = await track.audioStream(session: session, audioQuality: options.audioQuality, preferDolbyAtmos: options.preferDolbyAtmos) else {
			displayError(title: "Error while downloading track", content: "No stream for track \(track.title)")
			throw .streamUnavailable
		}
		let path = pathWithoutExtension.appendingPathExtension(stream.pathExtension)
		let filename = path.lastPathComponent
		if options.existingFiles == .skip, FileManager.default.fileExists(atPath: path.path) {
			logger.debug("Skipping existing file: \(filename)")
			return .skipped(path)
		}
		logger.debug("Downloading: \(filename)")
		
		do {
			try await store(stream, of: track, at: path)
		} catch {
			displayError(title: "Error while downloading track", content: "Download failed for track \(track.title). Error: \(error)")
			throw .transfer(underlying: error)
		}
		logger.debug("Download Finished: \(filename)")
		return .downloaded(path)
	}
	
	/// Tags the file before it gets to its place, so an interrupted download doesn't leave an untagged one there
	private func store(_ stream: AudioStream, of track: Track, at path: URL) async throws {
		let fileManager = FileManager.default
		try fileManager.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
		let temporaryDirectory = try fileManager.replacementDirectory(for: path)
		defer { try? fileManager.removeItem(at: temporaryDirectory) }
		
		// A short name, as the tag writers add another directory and Windows limits the length of paths
		let temporaryFile = temporaryDirectory.appendingPathComponent("track").appendingPathExtension(stream.pathExtension)
		try await stream.download(to: temporaryFile)
		await metadata.setMetadata(for: track, at: temporaryFile)
		// Tagging doesn't throw when cancelled, but leaves out what it couldn't load
		try Task.checkCancellation()
		
		if fileManager.fileExists(atPath: path.path) {
			try fileManager.replaceItem(at: path, withItemAt: temporaryFile)
		} else {
			try fileManager.moveItem(at: temporaryFile, to: path)
		}
	}
	
	@discardableResult
	public func download(tracks: [Track], parentFolder: String = "", options: DownloadOptions) async -> DownloadResult {
		let task = downloadStatus.startTask(title: parentFolder.isEmpty ? "\(tracks.count) Tracks" : parentFolder)
		defer { downloadStatus.finishTask(task) }
		
		return await downloadTracks(tracks, parentFolder: parentFolder, options: options, task: task)
	}
	
	/// Downloads the tracks a download skipped after all, replacing their files
	@discardableResult
	public func replace(_ skippedTracks: [DownloadResult.SkippedTrack], options: DownloadOptions) async -> DownloadResult {
		let task = downloadStatus.startTask(title: skippedTracks.count == 1 ? skippedTracks[0].track.title : "\(skippedTracks.count) Tracks")
		defer { downloadStatus.finishTask(task) }
		
		var options = options
		options.existingFiles = .overwrite
		return await downloadTracks(skippedTracks.map { ($0.track, $0.file.deletingPathExtension()) }, options: options, task: task)
	}
	
	private func downloadTracks(_ tracks: [Track], parentFolder: String, options: DownloadOptions, task: DownloadTask) async -> DownloadResult {
		let tracks = withoutDuplicates(tracks)
		let names = Self.uniqueNames(Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, fileSystemName(formFileName($0))) }))
		let tracksAndPaths = tracks.map { ($0, path(in: options.destination, parentFolder: parentFolder, name: names[$0.id]!)) }
		return await downloadTracks(tracksAndPaths, options: options, task: task)
	}
	
	/// - Parameter tracks: With the paths of their files, without extensions
	private func downloadTracks(_ tracks: [(Track, URL)], options: DownloadOptions, task: DownloadTask) async -> DownloadResult {
		defer { task.track = nil }
		
		var result = DownloadResult()
		for (index, (track, path)) in tracks.enumerated() {
			task.track = DownloadTask.Step(title: track.title, index: index + 1, count: tracks.count)
			do {
				switch try await downloadTrack(track, to: path, options: options) {
				case .downloaded:
					result.downloadedTracks += 1
				case .skipped(let file):
					result.skippedTracks.append(DownloadResult.SkippedTrack(track: track, file: file))
				}
			} catch {
				result.failures.append(DownloadResult.Failure(item: .track(track), error: error))
			}
		}
		logger.debug("Track Download Done!")
		return result
	}
	
	/// The file that the download of a video to the path would replace
	private func existingVideo(at path: URL) -> URL? {
		var candidates = [path]
#if !canImport(AVFoundation)
		// With ffmpeg, a transport stream from before can be downloaded again to get an MP4 file
		if FFmpeg.executable == nil {
			candidates.append(path.deletingPathExtension().appendingPathExtension("ts"))
		}
#endif
		return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
	}
	
	/// Doesn't use the audio options, as videos come in a single quality
	@discardableResult
	public func download(video: Video, parentFolder: String = "", options: DownloadOptions) async throws(DownloadError) -> DownloadOutcome {
		let filename = formFileName(video)
		let path = path(in: options.destination, parentFolder: parentFolder, name: fileSystemName(filename)).appendingPathExtension("mp4")
		if options.existingFiles == .skip, let file = existingVideo(at: path) {
			logger.debug("Skipping existing video: \(filename)")
			return .skipped(file)
		}
		
		let task = downloadStatus.startTask(title: "\(video.title) – \(video.artists.formArtistString())")
		defer { downloadStatus.finishTask(task) }
		
		guard let url = await video.videoUrl(session: session) else {
			displayError(title: "Error while downloading video", content: "Couldn't get Video URL for \(video.title)")
			throw .streamUnavailable
		}
		logger.debug("Downloading Video: \(filename)")
		
		let tags = await metadata.tags(for: video)
		let file: URL
		do {
			file = try await HLSDownloader.download(url, to: path, tags: tags) { progress in
				task.progress = progress
			}
		} catch {
			displayError(title: "Error while downloading video", content: "Download failed for video \(video.title). Error: \(error)")
			throw .transfer(underlying: error)
		}
		logger.debug("Download Finished: \(filename)")
		return .downloaded(file)
	}
	
	@discardableResult
	public func download(album: Album, parentFolder: String = "", options: DownloadOptions) async -> DownloadResult {
		let folderName = formFolderName(album)
		let task = downloadStatus.startTask(title: folderName)
		defer { downloadStatus.finishTask(task) }
		
		return await downloadAlbum(album, folder: "\(parentFolder.isEmpty ? "" : "\(parentFolder)/")\(fileSystemName(folderName))", options: options, task: task)
	}
	
	private func downloadAlbum(_ album: Album, folder: String, options: DownloadOptions, task: DownloadTask) async -> DownloadResult {
		guard let tracks = await session.albumTracks(albumId: album.id) else {
			return DownloadResult(failures: [DownloadResult.Failure(item: .album(album), error: .contentsUnavailable)])
		}
		return await downloadTracks(tracks, parentFolder: folder, options: options, task: task)
	}
	
	@discardableResult
	public func downloadAllAlbums(from artist: Artist, parentFolder: String = "", options: DownloadOptions) async -> DownloadResult {
		let task = downloadStatus.startTask(title: artist.name)
		defer { downloadStatus.finishTask(task) }
		
		guard let artistAlbums = await session.artistAlbums(artistId: artist.id) else {
			return DownloadResult(failures: [DownloadResult.Failure(item: .artist(artist), error: .contentsUnavailable)])
		}
		let albums = withoutDuplicates(artistAlbums)
		// Tidal often has several versions of an album with the same title
		let names = Self.uniqueNames(Dictionary(uniqueKeysWithValues: albums.map { ($0.id, fileSystemName(formFolderName($0))) }))
		let artistFolder = "\(parentFolder.isEmpty ? "" : "\(parentFolder)/")\(fileSystemName(artist.name))"
		
		var result = DownloadResult()
		for (index, album) in albums.enumerated() {
			task.album = DownloadTask.Step(title: album.title, index: index + 1, count: albums.count)
			result.append(await downloadAlbum(album, folder: "\(artistFolder)/\(names[album.id]!)", options: options, task: task))
		}
		return result
	}
	
	@discardableResult
	public func download(playlist: Playlist, parentFolder: String = "", options: DownloadOptions) async -> DownloadResult {
		let task = downloadStatus.startTask(title: playlist.title)
		defer { downloadStatus.finishTask(task) }
		
		guard let tracks = await session.playlistTracks(playlistId: playlist.uuid) else {
			return DownloadResult(failures: [DownloadResult.Failure(item: .playlist(playlist), error: .contentsUnavailable)])
		}
		return await downloadTracks(tracks, parentFolder: "\(parentFolder.isEmpty ? "" : "\(parentFolder)/")\(fileSystemName(playlist.title))", options: options, task: task)
	}
}
