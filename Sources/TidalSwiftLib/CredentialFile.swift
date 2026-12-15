//
//  CredentialFile.swift
//  TidalSwiftLib
//
//  Created by Melvin Gundlach on 15.12.26.
//  Copyright © 2026 Melvin Gundlach. All rights reserved.
//

#if !canImport(Security)
import Foundation

/// Stands in for the keychain where there is none, with a file per item that only the user can read
///
/// The files are in `$XDG_CONFIG_HOME/<service>`, or `~/.config/<service>` without that variable.
/// Like the login keychain, it protects them from other users, not from the user's own processes.
enum Keychain {
	private static func url(service: String, account: String) -> URL {
		let configuration = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
			?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config", directoryHint: .isDirectory)
		return configuration
			.appending(path: service, directoryHint: .isDirectory)
			.appending(path: "\(account).credentials", directoryHint: .notDirectory)
	}
	
	/// Returns nil if the item doesn't exist
	static func load(service: String, account: String) throws -> Data? {
		let url = url(service: service, account: account)
		guard FileManager.default.fileExists(atPath: url.path) else {
			return nil
		}
		return try Data(contentsOf: url)
	}
	
	static func save(_ data: Data, service: String, account: String) throws {
		let url = url(service: service, account: account)
		let directory = url.deletingLastPathComponent()
		let fileManager = FileManager.default
		try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
		// The folder keeps others out while the file is written, before it gets its own permissions
		try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
		try data.write(to: url, options: .atomic)
		try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
	}
	
	static func delete(service: String, account: String) throws {
		let url = url(service: service, account: account)
		guard FileManager.default.fileExists(atPath: url.path) else {
			return
		}
		try FileManager.default.removeItem(at: url)
	}
}
#endif
