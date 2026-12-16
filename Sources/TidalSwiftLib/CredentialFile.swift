//
//  CredentialFile.swift
//  TidalSwiftLib
//
//  Created by Melvin Gundlach on 15.12.26.
//  Copyright © 2026 Melvin Gundlach. All rights reserved.
//

#if !canImport(Security)
import Foundation
#if os(Windows)
import WinSDK
#endif

/// Stands in for the keychain where there is none, with a file per item that only the user can read
///
/// The files are in `$XDG_CONFIG_HOME/<service>`, or `~/.config/<service>` without that variable.
/// On Windows, they're in `%LOCALAPPDATA%\<service>`, encrypted for the user with DPAPI.
/// Like the login keychain, it protects them from other users, not from the user's own processes.
enum Keychain {
	private static func url(service: String, account: String) -> URL {
#if os(Windows)
		let configuration = ProcessInfo.processInfo.environment["LOCALAPPDATA"].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
			?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "AppData/Local", directoryHint: .isDirectory)
#else
		let configuration = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
			?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config", directoryHint: .isDirectory)
#endif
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
#if os(Windows)
		return try unprotect(Data(contentsOf: url))
#else
		return try Data(contentsOf: url)
#endif
	}
	
	static func save(_ data: Data, service: String, account: String) throws {
		let url = url(service: service, account: account)
		let directory = url.deletingLastPathComponent()
		let fileManager = FileManager.default
		try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
#if os(Windows)
		// The folder is the user's alone already, and DPAPI encrypts the file for them
		try protect(data).write(to: url, options: .atomic)
#else
		// The folder keeps others out while the file is written, before it gets its own permissions
		try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
		try data.write(to: url, options: .atomic)
		try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
#endif
	}
	
	static func delete(service: String, account: String) throws {
		let url = url(service: service, account: account)
		guard FileManager.default.fileExists(atPath: url.path) else {
			return
		}
		try FileManager.default.removeItem(at: url)
	}
	
#if os(Windows)
	struct DPAPIError: Error, CustomStringConvertible {
		let code: DWORD
		
		var description: String {
			"DPAPI failed with error \(code)"
		}
	}
	
	/// The data encrypted with a key of the Windows user
	private static func protect(_ data: Data) throws -> Data {
		try transform(data) { input, output in
			CryptProtectData(input, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), output)
		}
	}
	
	private static func unprotect(_ data: Data) throws -> Data {
		try transform(data) { input, output in
			CryptUnprotectData(input, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), output)
		}
	}
	
	private static func transform(_ data: Data, with function: (UnsafeMutablePointer<DATA_BLOB>, UnsafeMutablePointer<DATA_BLOB>) -> Bool) throws -> Data {
		var data = data
		return try data.withUnsafeMutableBytes { bytes in
			var input = DATA_BLOB(cbData: DWORD(bytes.count), pbData: bytes.baseAddress?.assumingMemoryBound(to: BYTE.self))
			var output = DATA_BLOB()
			guard function(&input, &output), let result = output.pbData else {
				throw DPAPIError(code: GetLastError())
			}
			defer { LocalFree(result) }
			return Data(bytes: result, count: Int(output.cbData))
		}
	}
#endif
}
#endif
