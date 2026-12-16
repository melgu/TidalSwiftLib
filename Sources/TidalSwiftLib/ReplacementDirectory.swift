//
//  ReplacementDirectory.swift
//  TidalSwiftLib
//
//  Created by Melvin Gundlach on 15.12.26.
//  Copyright © 2026 Melvin Gundlach. All rights reserved.
//

import Foundation
#if os(Windows)
import WinSDK
#endif

extension FileManager {
	/// A new directory on the volume of `url`, to write a file in that then replaces the one at `url`
	///
	/// Outside Apple's platforms, Foundation's `itemReplacementDirectory` puts the directory into a folder named after the file,
	/// which stays behind when the directory is removed. A hidden directory next to the file takes its place there.
	/// Its name leaves out the file's, as the file in it has that name again, which would double the path's length:
	/// a long title would exceed the 255 bytes a name can have on Linux, or the 260 characters of a path on Windows.
	nonisolated func replacementDirectory(for url: URL) throws -> URL {
#if canImport(Darwin)
		try self.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
#else
		let directory = url.deletingLastPathComponent().appendingPathComponent(".replacement-\(UUID().uuidString)", isDirectory: true)
		try createDirectory(at: directory, withIntermediateDirectories: true)
		return directory
#endif
	}
	
	/// Replaces the file at `url` with the one at `newItemUrl`, which takes its place
	///
	/// Foundation doesn't implement `replaceItemAt` on Windows, where `MoveFileExW` replaces the file instead.
	nonisolated func replaceItem(at url: URL, withItemAt newItemUrl: URL) throws {
#if os(Windows)
		let source = newItemUrl.withUnsafeFileSystemRepresentation { String(cString: $0!) }
		let destination = url.withUnsafeFileSystemRepresentation { String(cString: $0!) }
		let succeeded = source.withCString(encodedAs: UTF16.self) { source in
			destination.withCString(encodedAs: UTF16.self) { destination in
				MoveFileExW(source, destination, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
			}
		}
		guard succeeded else {
			throw CocoaError(.fileWriteUnknown, userInfo: [
				NSFilePathErrorKey: destination,
				NSUnderlyingErrorKey: NSError(domain: "Win32", code: Int(GetLastError()))
			])
		}
#else
		_ = try replaceItemAt(url, withItemAt: newItemUrl)
#endif
	}
}
