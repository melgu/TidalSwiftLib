# TidalSwiftLib

Swift library for the unofficial Tidal API: login, search, playlists, favorites, artists, albums, mixes, lyrics, and downloads with metadata. It's the library behind the [TidalSwift](https://github.com/melgu/TidalSwift) app and the [`tidal` command line tool](https://github.com/melgu/TidalSwiftCLI).

Requires macOS 14 or iOS 17 and Swift 6.2. It also builds on Linux and Windows, with a few differences: the login is stored in a file instead of the Keychain (see below), videos need [ffmpeg](https://ffmpeg.org) to become MP4 files and are otherwise kept as the MPEG transport stream Tidal sends (`.ts`) without tags, and `makeAsset(options:)` for playback doesn't exist, as it needs AVFoundation.



## Installation

Add the package to your `Package.swift`:

```swift
dependencies: [
	.package(url: "https://github.com/melgu/TidalSwiftLib", .upToNextMinor(from: "0.2.0"))
],
targets: [
	.target(name: "MyApp", dependencies: ["TidalSwiftLib"])
]
```

In Xcode, choose File › Add Package Dependencies… and enter the URL, with the dependency rule "Up to Next Minor Version".

Until 1.0.0, the API is still settling: a new minor version (0.3.0) can contain breaking changes, a new patch version (0.2.1) doesn't.



## Usage

`Session` is the entry point. It stores the login in the login Keychain under the service you pass, so give each app its own. On Linux, it goes into a file only the user can read, in `$XDG_CONFIG_HOME/<service>` or `~/.config/<service>`. On Windows, it goes into a file in `%LOCALAPPDATA%\<service>`, encrypted for the user with DPAPI.

```swift
import TidalSwiftLib

let session = Session(config: nil, keychainService: "com.example.MyApp")

if !session.loadSession() {
	for await state in session.startAuthorization() {
		switch state {
		case .waiting:
			break
		case .pending(let loginUrl, let expiration):
			print("Open \(loginUrl) before \(expiration) and approve the login")
		case .success:
			session.saveConfig()
		case .failure(let error):
			print("Login failed: \(error)")
		}
	}
}

if let results = await session.search(for: "Jacob Collier") {
	for album in results.albums {
		print(album.title)
	}
}
```

### Logins

There are two ways to log in, which get different streams. A session can hold one of each for the same account, and then picks the right one for every stream.

| | Device login | PKCE login |
|---|---|---|
| Flow | `startAuthorization()`: approve a code in the browser | `startPKCEAuthorization()`: log in in the browser, then pass the address of the error page Tidal shows to `finishPKCEAuthorization(_:redirectUrl:)` |
| Qualities | High (FLAC 16 bit / 44.1 kHz) | Low, High and Max (FLAC up to 24 bit / 192 kHz) |
| Dolby Atmos | Yes | No, tracks play in stereo |

Whichever login comes first is the main one. Logging in with the other kind adds it as the second login, `loginKinds` tells which ones the session holds.

Apps on Apple platforms can spare their users copying the address: start the PKCE login with `PKCEAuthorization.appRedirectUrl`, which an `ASWebAuthenticationSession` can catch. In SwiftUI:

```swift
@Environment(\.webAuthenticationSession) private var webAuthenticationSession

let authorization = session.startPKCEAuthorization(redirectUrl: PKCEAuthorization.appRedirectUrl)
let redirectUrl = try await webAuthenticationSession.authenticate(using: authorization.loginUrl, callbackURLScheme: PKCEAuthorization.appRedirectUrl.scheme!)
try await session.finishPKCEAuthorization(authorization, redirectUrl: redirectUrl)
```

### Playing and Storing Tracks

`Track.audioStream(session:audioQuality:preferDolbyAtmos:)` returns the stream. Some streams are split into segments, so play them through `makeAsset(options:)` and store them with `download(to:)` instead of using their `url` directly.

```swift
if let stream = await track.audioStream(session: session, audioQuality: .max, preferDolbyAtmos: false) {
	let player = AVPlayer(playerItem: AVPlayerItem(asset: stream.makeAsset()))
	player.play()
}
```

### Logging

The library logs with OSLog under the subsystem `de.melgu.TidalSwiftLib` and never writes to stdout, so command line tools can use stdout for their output.



## Contributing

Please read the [contribution guidelines](CONTRIBUTING.md) before opening an issue or pull request. They include the policy on the use of AI.



## License

TidalSwiftLib is licensed under the [GNU General Public License v3.0](LICENSE). Apps that use it have to be released under the GPL as well.
