//
//  Logger.swift
//  TidalSwiftLib
//
//  Created by Melvin Gundlach on 29.10.26.
//  Copyright © 2026 Melvin Gundlach. All rights reserved.
//

import Foundation
#if canImport(OSLog)
import OSLog
#endif

extension Logger {
	nonisolated init(category: String) {
		self.init(subsystem: "de.melgu.TidalSwiftLib", category: category)
	}
}

#if !canImport(OSLog)
/// Stands in for OSLog's `Logger` where there is none, writing to standard error
///
/// It stays quiet unless the environment variable `TIDALSWIFT_LOG` is set: `debug` writes every message, any other value notices and errors.
/// Values logged with `privacy: .private` are left out either way.
nonisolated struct Logger: Sendable {
	private enum Level: Int, Comparable {
		case debug, notice, error
		
		static func < (lhs: Level, rhs: Level) -> Bool {
			lhs.rawValue < rhs.rawValue
		}
	}
	
	private static let minimumLevel: Level? = switch ProcessInfo.processInfo.environment["TIDALSWIFT_LOG"] {
	case nil, "": nil
	case "debug": .debug
	default: .notice
	}
	
	let subsystem: String
	let category: String
	
	init(subsystem: String, category: String) {
		self.subsystem = subsystem
		self.category = category
	}
	
	func debug(_ message: LogMessage) {
		write(message, level: .debug)
	}
	
	func notice(_ message: LogMessage) {
		write(message, level: .notice)
	}
	
	func error(_ message: LogMessage) {
		write(message, level: .error)
	}
	
	private func write(_ message: LogMessage, level: Level) {
		guard let minimumLevel = Self.minimumLevel, level >= minimumLevel else { return }
		FileHandle.standardError.write(Data("[\(category)] \(level): \(message.text)\n".utf8))
	}
}

nonisolated enum LogPrivacy: Sendable {
	case `public`
	case `private`
}

nonisolated struct LogMessage: ExpressibleByStringInterpolation, Sendable {
	struct StringInterpolation: StringInterpolationProtocol {
		fileprivate var text = ""
		
		init(literalCapacity: Int, interpolationCount: Int) {
			text.reserveCapacity(literalCapacity)
		}
		
		mutating func appendLiteral(_ literal: String) {
			text += literal
		}
		
		mutating func appendInterpolation<T>(_ value: T, privacy: LogPrivacy? = nil) {
			text += privacy == .private ? "<private>" : String(describing: value)
		}
	}
	
	let text: String
	
	init(stringLiteral value: String) {
		text = value
	}
	
	init(stringInterpolation: StringInterpolation) {
		text = stringInterpolation.text
	}
}
#endif
