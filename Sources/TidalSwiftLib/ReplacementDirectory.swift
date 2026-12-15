//
//  ReplacementDirectory.swift
//  TidalSwiftLib
//
//  Created by Melvin Gundlach on 15.12.26.
//  Copyright © 2026 Melvin Gundlach. All rights reserved.
//

import Foundation

extension FileManager {
	/// A new directory on the volume of `url`, to write a file in that then replaces the one at `url`
	///
	/// Outside Apple's platforms, Foundation's `itemReplacementDirectory` puts the directory into a folder named after the file,
	/// which stays behind when the directory is removed. A hidden directory next to the file takes its place there.
	nonisolated func replacementDirectory(for url: URL) throws -> URL {
#if canImport(Darwin)
		try self.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
#else
		let directory = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent)-\(UUID().uuidString)", isDirectory: true)
		try createDirectory(at: directory, withIntermediateDirectories: true)
		return directory
#endif
	}
}
