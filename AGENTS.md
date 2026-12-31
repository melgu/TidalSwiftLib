# Repository Guidelines

## About This Project

TidalSwiftLib is a Swift package for the unofficial Tidal API: session and login, codable models, search, playlists, favorites, downloads, and metadata tagging. The [TidalSwift](https://github.com/melgu/TidalSwift) app and the [`tidal` command line tool](https://github.com/melgu/TidalSwiftCLI) depend on it, and other people can use it in their own apps. Keep it platform-agnostic: no UI code, and nothing that only one client needs.

## Project Structure & Module Organization

`Sources/TidalSwiftLib` holds the library. `Session` holds the API endpoints, grouped by area (`Album.swift`, `Playlist.swift`, `Login.swift`, …), and `Codables` the models.
`docs` holds developer notes: API research, investigations, and plans for larger changes. Check it for background before working on a related area, and add findings there that are worth keeping but don't belong in code comments.

Changes to the public API affect the app, the command line tool and outside users. Keep them source compatible where possible, and bump the version accordingly (semantic versioning, tags like `1.2.0`).

## Architecture

**Networking (`Network.swift`):** Async/await HTTP client supporting GET/POST/DELETE. All Tidal API calls go through `Session` (`Session/Session.swift`), which holds auth state and constructs requests. Its requests (`Session/Requests.swift`) throw a `RequestError` when Tidal answers with a status other than 2xx, so a function that ignores the response still notices a rejected change. The login (tokens and client ID) is stored in the login keychain through `Keychain.swift`, not UserDefaults, under the `keychainService` passed to `Session`. Without the Security framework, `CredentialFile.swift` takes its place with a file the user alone can read. API credentials live in `Config.swift` — treat these as sensitive.

**Downloads (`Download.swift`):** Downloads tracks, albums, artists, playlists and videos into the destination given by `DownloadOptions`, which also sets audio quality, Dolby Atmos and whether existing files are skipped or overwritten. A file only gets to its place once it's complete and tagged, as skipping would keep an incomplete one forever. Tracks of a folder with the same file name get a number, in the order of their IDs, so repeating a download finds the same files. `Metadata` tags downloaded tracks without dependencies: `FLACTagWriter` writes Vorbis comment and picture blocks, `MP4TagWriter` uses an AVFoundation passthrough export. Without AVFoundation, `MP4BoxTagWriter` rewrites the `moov` box itself, merging its items into an existing `ilst` (AAC keeps its gapless playback info `iTunSMPB` there) and moving the chunk and fragment offsets behind it.

**Platforms:** The library runs on Apple's platforms, Linux and Windows, and the command line tool uses it on all three. Code that needs an Apple framework sits behind `#if canImport(…)`, with a stand-in where the feature has to work everywhere: `Logger.swift` replaces OSLog (silent unless `TIDALSWIFT_LOG` is set to `debug` or any other value), `PortableSHA256` replaces CryptoKit for the PKCE challenge, `ImageHeader` replaces ImageIO for the FLAC cover, and `CredentialFile.swift` replaces the keychain. `PortableSHA256`, `ImageHeader`, `MP4BoxTagWriter` and `FFmpeg` are built on Apple's platforms too, so the tests compare them with the originals. Without AVFoundation, there's no playback (`makeAsset`), and `FFmpeg` puts videos into MP4 files if `ffmpeg` is in `PATH`; otherwise they're kept as transport streams (`.ts`), which `HLSDownloader.download` returns. The `FFmpegTests` run only where ffmpeg is installed. Files that use `URLSession` or `XMLParser` import `FoundationNetworking` or `FoundationXML` where those exist. Write replacement files through `FileManager.replacementDirectory(for:)`, as Linux's `itemReplacementDirectory` leaves a folder behind, and put them in place with `FileManager.replaceItem(at:withItemAt:)`, as Windows has no `replaceItemAt`. Windows needs its own code in a few more places, behind `#if os(Windows)`: `CredentialFile.swift` encrypts the file with DPAPI, `Download` replaces the characters Windows forbids in file names, and `FFmpeg` reads `Path`. Build and test there on a Windows machine with Swift installed; there's no cross-compiling from the Mac.

**Models (`Codables/`):** `Codable` structs for every Tidal entity — `Album`, `Artist`, `Track`, `Video`, `Playlist`, login responses, etc. Mark new ones `nonisolated` and `Sendable`: `Response.decoded(with:)` decodes off the main actor, as large lists would freeze an app otherwise.

**Exports and backups:** `PlaylistExport` and `AccountBackup` are file formats with a `formatVersion`, not models: they keep IDs and what's needed to find an item again, so they don't change with the models. Raise the version when a file can no longer be read by an older version. `PlaylistImport.swift` and `AccountRestore.swift` write them back, see `docs/account-backup.md`.

The package has no dependencies.

## Build, Test, and Development Commands

- `swift build`
  Build the library.
- `xcodebuild -scheme TidalSwiftLib -destination 'platform=macOS' build`
  Build it with Xcode's toolchain, as the app does.
- `swift test --filter TidalSwiftLibTests`
  Run the unit tests in `Tests/TidalSwiftLibTests` (Swift Testing). They cover logic that needs no network: link parsing, the HLS and DASH parsers, parameter encoding, secret redaction, the PKCE setup and the tag writers. Requests are tested by giving a `Session` a fake `transport` that answers without the network, e.g. with the status codes Tidal rejects a change with (`RejectedRequestTests.swift`). Internal API is reached with `@testable import`.
- `swift test --filter TidalSwiftLibLiveTests`
  Run the tests in `Tests/TidalSwiftLibLiveTests` against the real Tidal API, to notice when it changes. They need a login: the first run copies the command line tool's login (`tidal login`) to its own Keychain item, `de.melgu.TidalSwiftLib.tests`, which macOS asks to allow once. Delete that item to copy the login again. Tests that change the account are prepared in `WritingTests.swift`, but disabled.

Plain `swift test` runs both targets, so pass a filter to leave out the live tests, which need the network and take a few seconds.

- `container run --rm -m 8G -v "$PWD":/src -v /tmp/linux-build:/build -w /src swift:latest swift test --scratch-path /build --filter TidalSwiftLibTests`
  Build and test on Linux with Apple's `container` tool (`brew install container`), or the same `docker run`. The scratch path keeps the Linux build out of `.build`. Check changes that touch Apple frameworks or Foundation APIs this way, as Foundation differs on Linux.

To work on the library together with the app or the command line tool, clone the repos next to each other. Dragging this folder into the TidalSwift Xcode project uses it in place of the released version; the command line tool's `Package.swift` can point to `../TidalSwiftLib` with `.package(path:)`.

## Coding Style & Naming Conventions

Indent with tabs, one per level, never spaces. Xcode and many tools default to four spaces, so check new code. `.editorconfig` encodes this for editors that support it.
Types use `UpperCamelCase`; functions/properties use `lowerCamelCase`; file names match the primary type/feature.
Prefer `async/await` over callback-style APIs.
Never mess with indentation or whitespace on unrelated lines, but make sure that new or edited blocks have correct indentation.
Blank lines inside a type or function carry the indentation of the surrounding block (e.g. a single tab between two methods), they are not left empty. Only blank lines at the top level of a file are empty. Editors and tools tend to strip this whitespace, so check the diff of new or edited code for bare blank lines (`git diff | grep -n '^+$'`).
Default Actor Isolation is set to `MainActor`, with the upcoming features of Approachable Concurrency enabled in `Package.swift`.
Log with OSLog instead of `print`: declare `private let logger = Logger(category: "<FileName>")` per file, using the `Logger(category:)` init in `Logger.swift` (subsystem `de.melgu.TidalSwiftLib`). Import OSLog inside `#if canImport(OSLog)`; the stand-in for Linux has only `debug`, `notice` and `error`, and the privacy options `.public` and `.private`. The library must not write to stdout, as a command line tool's output would break. Log tokens, credentials and request headers only with `privacy: .private`, never `.public`; `Network` logs bodies and responses only in debug builds, with secrets redacted.

## Commit & Pull Request Guidelines

Match the existing commit style: short, imperative, and specific (`Fix login`, `Add video downloads`).
Keep commits scoped to one logical change.
PRs should include:
- concise summary of user-visible/technical changes
- linked issue (if available)
- manual test notes

[CONTRIBUTING.md](CONTRIBUTING.md) has the rules for contributions from outside, including the AI policy. If you're an agent working for an outside contributor, tell them about it before preparing an issue or pull request: they have to disclose the use of AI, understand the change, review everything before it's posted, and test it themselves with a real Tidal account.

## Security & Configuration Tips

Do not add personal tokens, account data, or local secrets to commits.
Treat auth/config constants in `Config.swift` as sensitive integration settings; discuss API/auth changes in the PR description.
