import AppKit
import Foundation
import SwiftUI

// MARK: - Domain

enum Profile: String, CaseIterable, Codable, Identifiable {
    case study = "Study", gaming = "Gaming", work = "Work"
    var id: String { rawValue }
}

enum MusicProvider: String, CaseIterable, Codable, Identifiable {
    case spotify = "Spotify", appleMusic = "Apple Music"
    var id: String { rawValue }
}

struct PlaylistSelection: Codable, Equatable {
    var provider: MusicProvider
    /// Apple Music playlist name, or a Spotify playlist URI/URL.
    var playlist: String
}

enum SafariMediaState: Equatable {
    case videoPlaying, videoPaused, noVideo, unavailable
}

struct SafariMediaObservation {
    var state: SafariMediaState
    var url: String?
}

struct SafariTabTarget: Codable, Equatable, Identifiable {
    var windowIndex: Int
    var tabIndex: Int
    var title: String
    var url: String

    var id: String { "\(windowIndex):\(tabIndex)" }
    var label: String { "\(title.isEmpty ? "Untitled tab" : title) — \(url)" }
}

enum PlaybackAction: Equatable {
    case startPlaylist(PlaylistSelection)
    case pause(MusicProvider)
    case resume(MusicProvider)
}

// MARK: - Media state detector

protocol MediaStateDetecting {
    func detect(target: SafariTabTarget?) async -> SafariMediaObservation
}

struct SafariMediaStateDetector: MediaStateDetecting {
    func detect(target: SafariTabTarget?) async -> SafariMediaObservation {
        guard let target else { return SafariMediaObservation(state: .unavailable, url: nil) }
        let script = #"""
        tell application "Safari"
          if (count of windows) < \#(target.windowIndex) then return "unavailable" & linefeed
          if (count of tabs of window \#(target.windowIndex)) < \#(target.tabIndex) then return "unavailable" & linefeed
          set t to tab \#(target.tabIndex) of window \#(target.windowIndex)
          set currentURL to URL of t
          set resultText to do JavaScript "(()=>{const vs=[...document.querySelectorAll('video')].filter(v=>v.readyState>0);if(vs.some(v=>!v.paused&&!v.ended))return 'playing';return vs.length?'paused':'none'})()" in t
          return resultText & linefeed & currentURL
        end tell
        """#
        do {
            let result = try await runAppleScript(script).trimmingCharacters(in: .newlines)
            let fields = result.components(separatedBy: "\n")
            guard let mediaResult = fields.first else {
                return SafariMediaObservation(state: .unavailable, url: nil)
            }
            let url = fields.count > 1 ? fields.dropFirst().joined(separator: "\n") : nil
            let state: SafariMediaState
            switch mediaResult {
            case "playing": state = .videoPlaying
            case "paused": state = .videoPaused
            case "none": state = .noVideo
            default: state = .unavailable
            }
            return SafariMediaObservation(state: state, url: url?.isEmpty == true ? nil : url)
        } catch { return SafariMediaObservation(state: .unavailable, url: nil) }
    }
}

struct SafariTabCatalog {
    func loadTabs() async throws -> [SafariTabTarget] {
        let script = #"""
        tell application "Safari"
          set tabData to {}
          repeat with windowIndex from 1 to count of windows
            set currentWindow to window windowIndex
            repeat with tabIndex from 1 to count of tabs of currentWindow
              set tabItem to tab tabIndex of currentWindow
              set end of tabData to {windowIndex, tabIndex, name of tabItem as text, URL of tabItem as text}
            end repeat
          end repeat
          return tabData
        end tell
        """#
        let result = try await runAppleScriptDescriptor(script)
        guard result.numberOfItems > 0 else { return [] }
        return (1...result.numberOfItems).compactMap { rowIndex in
            guard let row = result.atIndex(rowIndex), row.numberOfItems == 4,
                  let windowNumber = row.atIndex(1), let tabNumber = row.atIndex(2),
                  let titleDescriptor = row.atIndex(3), let urlDescriptor = row.atIndex(4),
                  let title = titleDescriptor.stringValue, let url = urlDescriptor.stringValue else { return nil }
            return SafariTabTarget(
                windowIndex: Int(windowNumber.int32Value),
                tabIndex: Int(tabNumber.int32Value),
                title: title,
                url: url
            )
        }
    }
}

// MARK: - Rule engine

struct PlaybackRuleEngine {
    func action(for state: SafariMediaState, previousState: SafariMediaState?, selection: PlaylistSelection?, forcePlaylistStart: Bool, suspended: Bool) -> PlaybackAction? {
        guard !suspended else { return nil }
        switch state {
        case .videoPlaying:
            guard let provider = selection?.provider else { return nil }
            return .pause(provider)
        case .videoPaused:
            guard let selection, !selection.playlist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            if forcePlaylistStart { return .startPlaylist(selection) }
            if previousState == .videoPlaying { return .resume(selection.provider) }
            if previousState != .videoPaused { return .startPlaylist(selection) }
            return nil
        case .noVideo, .unavailable: return nil
        }
    }
}

// MARK: - Action executor

protocol PlaybackActionExecuting {
    func execute(_ action: PlaybackAction) async throws
}

struct SystemPlaybackActionExecutor: PlaybackActionExecuting {
    func execute(_ action: PlaybackAction) async throws {
        switch action {
        case .pause(let provider):
            _ = try await runAppleScript("tell application \"\(provider.appleScriptName)\" to pause")
        case .resume(let provider):
            _ = try await runAppleScript("tell application \"\(provider.appleScriptName)\" to play")
        case .startPlaylist(let selection):
            switch selection.provider {
            case .appleMusic:
                let name = selection.playlist.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                let script = #"""
                tell application "Music"
                  set p to first playlist whose name is "\#(name)"
                  play p
                end tell
                """#
                _ = try await runAppleScript(script)
            case .spotify:
                var uri = selection.playlist.trimmingCharacters(in: .whitespacesAndNewlines)
                if let url = URL(string: uri), url.host?.contains("spotify.com") == true,
                   let id = url.pathComponents.last, !id.isEmpty {
                    uri = "spotify:playlist:\(id)"
                }
                let value = uri.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                _ = try await runAppleScript(#"tell application "Spotify" to play track "\#(value)""#)
            }
        }
    }
}

private extension MusicProvider {
    var appleScriptName: String { self == .spotify ? "Spotify" : "Music" }
}

protocol MusicPlaylistLoading {
    func loadPlaylists() async throws -> [String]
}

struct AppleMusicPlaylistLoader: MusicPlaylistLoading {
    func loadPlaylists() async throws -> [String] {
        let script = #"""
        tell application "Music"
          set outputText to ""
          repeat with playlistItem in (get every user playlist)
            set outputText to outputText & (name of playlistItem as text) & linefeed
          end repeat
          return outputText
        end tell
        """#
        let output = try await runAppleScript(script)
        return Array(Set(output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

private func runAppleScript(_ source: String) async throws -> String {
    let result = try await runAppleScriptDescriptor(source)
    return result.stringValue ?? ""
}

private func runAppleScriptDescriptor(_ source: String) async throws -> NSAppleEventDescriptor {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
            var error: NSDictionary?
            guard let script = NSAppleScript(source: source) else {
                continuation.resume(throwing: NSError(domain: "Sonohop", code: 1))
                return
            }
            let result = script.executeAndReturnError(&error)
            if let error {
                let details = error as? [String: Any]
                let message = details?[NSAppleScript.errorMessage] as? String
                continuation.resume(throwing: NSError(
                    domain: "Sonohop.AppleScript",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: message ?? "AppleScript command failed."]
                ))
            } else { continuation.resume(returning: result) }
        }
    }
}

// MARK: - App state and menu bar UI

@MainActor
final class HelperModel: ObservableObject {
    @Published var activeProfile: Profile {
        didSet {
            defaults.set(activeProfile.rawValue, forKey: "activeProfile")
            lastMediaState = nil
            lastAction = nil
            lastObservedURL = nil
            awaitingPlaybackAfterNavigation = false
            forcePlaylistStart = true
            preparePlaylistEditor(for: activeProfile)
        }
    }
    @Published var isSuspended = false
    @Published var status = "Watching Safari"
    @Published private(set) var selections: [Profile: PlaylistSelection]
    @Published private(set) var safariTabs: [SafariTabTarget] = []
    @Published private(set) var selectedSafariTarget: SafariTabTarget?
    @Published var selectedSafariTabID = ""
    @Published var isLoadingSafariTabs = false
    @Published var safariTabError: String?
    @Published var editingProfile: Profile = .study
    @Published var editingProvider: MusicProvider = .spotify
    @Published var editingPlaylist = ""
    @Published var availableMusicPlaylists: [String] = []
    @Published var selectedMusicPlaylist = ""
    @Published var isLoadingMusicPlaylists = false
    @Published var musicPlaylistError: String?
    @Published var editorNotice = ""

    private let defaults = UserDefaults.standard
    private let detector: MediaStateDetecting = SafariMediaStateDetector()
    private let rules = PlaybackRuleEngine()
    private let executor: PlaybackActionExecuting = SystemPlaybackActionExecutor()
    private let playlistLoader: MusicPlaylistLoading = AppleMusicPlaylistLoader()
    private let safariTabCatalog = SafariTabCatalog()
    private var timer: Timer?
    private var lastAction: PlaybackAction?
    private var lastMediaState: SafariMediaState?
    private var lastObservedURL: String?
    private var awaitingPlaybackAfterNavigation = false
    private var forcePlaylistStart = false

    init() {
        activeProfile = Profile(rawValue: UserDefaults.standard.string(forKey: "activeProfile") ?? "Study") ?? .study
        if let data = UserDefaults.standard.data(forKey: "playlistSelections"),
           let decoded = try? JSONDecoder().decode([String: PlaylistSelection].self, from: data) {
            selections = Dictionary(uniqueKeysWithValues: decoded.compactMap { key, value in Profile(rawValue: key).map { ($0, value) } })
        } else { selections = [:] }
        if let data = UserDefaults.standard.data(forKey: "selectedSafariTab"),
           let target = try? JSONDecoder().decode(SafariTabTarget.self, from: data) {
            selectedSafariTarget = target
            selectedSafariTabID = target.id
        }
        preparePlaylistEditor(for: activeProfile)
        Task { await refreshSafariTabs() }
        startMonitoring()
    }

    var currentSelection: PlaylistSelection? { selections[activeProfile] }

    var selectedSafariTabIsAvailable: Bool {
        guard let selectedSafariTarget else { return false }
        return safariTabs.contains { $0.id == selectedSafariTarget.id }
    }

    func refreshSafariTabs() async {
        guard !isLoadingSafariTabs else { return }
        isLoadingSafariTabs = true
        safariTabError = nil
        defer { isLoadingSafariTabs = false }
        do {
            safariTabs = try await safariTabCatalog.loadTabs()
            if safariTabs.isEmpty {
                safariTabError = "No Safari tabs found. Open a Safari window, then reload tabs."
                if let saved = selectedSafariTarget { selectedSafariTabID = "stale:\(saved.id)" }
                return
            }
            guard let saved = selectedSafariTarget else { return }
            if let uniqueMatch = safariTabs.first(where: { $0.url == saved.url && $0.title == saved.title }),
                      safariTabs.filter({ $0.url == saved.url && $0.title == saved.title }).count == 1 {
                selectedSafariTarget = uniqueMatch
                selectedSafariTabID = uniqueMatch.id
                persistSafariTab(uniqueMatch)
            } else if let samePosition = safariTabs.first(where: { $0.id == saved.id }) {
                // Safari exposes a tab's position but no stable tab ID in its scripting dictionary.
                // Keep following this position when navigation changes its URL or title.
                selectedSafariTarget = samePosition
                selectedSafariTabID = samePosition.id
                persistSafariTab(samePosition)
            } else {
                selectedSafariTabID = "stale:\(saved.id)"
            }
        } catch {
            safariTabError = "Could not read Safari tabs: \(error.localizedDescription)"
        }
    }

    func selectSafariTab(id: String) {
        guard let target = safariTabs.first(where: { $0.id == id }) else { return }
        selectedSafariTarget = target
        selectedSafariTabID = target.id
        persistSafariTab(target)
        lastMediaState = nil
        lastAction = nil
        lastObservedURL = nil
        awaitingPlaybackAfterNavigation = false
        forcePlaylistStart = true
        safariTabError = nil
    }

    private func persistSafariTab(_ target: SafariTabTarget) {
        if let data = try? JSONEncoder().encode(target) { defaults.set(data, forKey: "selectedSafariTab") }
    }

    func preparePlaylistEditor(for profile: Profile) {
        editingProfile = profile
        let existing = selections[profile]
        editingProvider = existing?.provider ?? .spotify
        editingPlaylist = existing?.playlist ?? ""
        selectedMusicPlaylist = existing?.provider == .appleMusic ? existing?.playlist ?? "" : ""
        editorNotice = ""
        musicPlaylistError = nil
        if editingProvider == .appleMusic { Task { await loadMusicPlaylists() } }
    }

    func setEditingProvider(_ provider: MusicProvider) {
        editingProvider = provider
        selectedMusicPlaylist = selections[editingProfile]?.provider == .appleMusic
            ? selections[editingProfile]?.playlist ?? ""
            : ""
        editorNotice = ""
        musicPlaylistError = nil
        if provider == .appleMusic { Task { await loadMusicPlaylists() } }
    }

    func loadMusicPlaylists() async {
        guard !isLoadingMusicPlaylists else { return }
        isLoadingMusicPlaylists = true
        musicPlaylistError = nil
        defer { isLoadingMusicPlaylists = false }
        do {
            availableMusicPlaylists = try await playlistLoader.loadPlaylists()
            if selectedMusicPlaylist.isEmpty {
                selectedMusicPlaylist = availableMusicPlaylists.first ?? ""
            }
            if availableMusicPlaylists.isEmpty {
                musicPlaylistError = "No playlists found in Music."
            }
        } catch {
            musicPlaylistError = "Could not read Music playlists. Check Automation permission in System Settings."
        }
    }

    func setSelection(profile: Profile, provider: MusicProvider, playlist: String) {
        let cleaned = playlist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            editorNotice = "Enter a playlist name or URL before saving."
            return
        }
        selections[profile] = PlaylistSelection(provider: provider, playlist: cleaned)
        let encoded = Dictionary(uniqueKeysWithValues: selections.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(encoded) { defaults.set(data, forKey: "playlistSelections") }
        lastMediaState = nil
        lastAction = nil
        awaitingPlaybackAfterNavigation = false
        forcePlaylistStart = true
        editorNotice = "Saved \(profile.rawValue) playlist."
    }

    func savePlaylistEditor() {
        let value = editingProvider == .appleMusic ? selectedMusicPlaylist : editingPlaylist
        setSelection(profile: editingProfile, provider: editingProvider, playlist: value)
    }

    func toggleSuspended() {
        isSuspended.toggle()
        lastAction = nil
        status = isSuspended ? "Paused" : "Watching Safari"
    }

    private func startMonitoring() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.poll() }
        }
    }

    private func poll() async {
        guard !isSuspended else { return }
        guard selectedSafariTarget != nil else {
            status = "Select a Safari tab to monitor"
            return
        }
        let target = selectedSafariTarget
        let observation = await detector.detect(target: target)
        guard selectedSafariTarget == target else { return }
        guard !isSuspended else { return }
        if let observedURL = observation.url {
            if let lastObservedURL, lastObservedURL != observedURL {
                // A new page/video can briefly expose no player or a paused player while loading.
                // Do not interpret that initial state as the user pausing the previous video.
                awaitingPlaybackAfterNavigation = true
                lastMediaState = nil
                lastAction = nil
            }
            lastObservedURL = observedURL
        }
        let mediaState = observation.state
        switch mediaState {
        case .videoPlaying: status = "Safari video playing"
        case .videoPaused: status = "Safari video paused"
        case .noVideo: status = "No Safari video"
        case .unavailable: status = "Selected Safari tab unavailable (reload tabs and reselect)"
        }
        if mediaState == .noVideo || mediaState == .unavailable { return }
        if awaitingPlaybackAfterNavigation {
            guard mediaState == .videoPlaying else { return }
            awaitingPlaybackAfterNavigation = false
        }
        let action = rules.action(
            for: mediaState,
            previousState: lastMediaState,
            selection: currentSelection,
            forcePlaylistStart: forcePlaylistStart,
            suspended: isSuspended
        )
        guard let action else {
            if mediaState != .unavailable {
                lastMediaState = mediaState
                lastAction = nil
            }
            return
        }
        guard action != lastAction else {
            lastMediaState = mediaState
            return
        }
        do {
            try await executor.execute(action)
            lastAction = action
            lastMediaState = mediaState
            if case .startPlaylist = action { forcePlaylistStart = false }
        } catch {
            status = "Music control failed: \(error.localizedDescription)"
            // Keep the previous state so the command is retried on the next poll.
        }
    }
}

@main
struct SonohopApp: App {
    @StateObject private var model = HelperModel()
    var body: some Scene {
        MenuBarExtra("Sonohop", systemImage: "music.note") {
            MenuBarContent(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarContent: View {
    @ObservedObject var model: HelperModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "music.note").font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sonohop").font(.headline)
                    Text(model.status).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("Active profile").font(.subheadline.weight(.semibold))
                Picker("Active profile", selection: $model.activeProfile) {
                    ForEach(Profile.allCases) { profile in Text(profile.rawValue).tag(profile) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                if let selection = model.currentSelection {
                    Text("Playlist: \(selection.provider.rawValue) · \(selection.playlist)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                } else {
                    Text("No playlist set for this profile").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Safari tab to monitor").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Reload tabs") { Task { await model.refreshSafariTabs() } }
                        .disabled(model.isLoadingSafariTabs)
                }
                Picker("Safari tab", selection: Binding(
                    get: { model.selectedSafariTabID },
                    set: { model.selectSafariTab(id: $0) }
                )) {
                    Text("Select a Safari tab").tag("")
                    ForEach(model.safariTabs) { tab in
                        Text(tab.label).lineLimit(1).truncationMode(.middle).tag(tab.id)
                    }
                    if let saved = model.selectedSafariTarget, !model.selectedSafariTabIsAvailable {
                        Text("\(saved.label) (reload or reselect)").lineLimit(1).truncationMode(.middle).tag("stale:\(saved.id)")
                    }
                }
                .disabled(model.isLoadingSafariTabs || model.safariTabs.isEmpty)
                if model.isLoadingSafariTabs {
                    ProgressView("Loading Safari tabs…").controlSize(.small)
                } else if let error = model.safariTabError {
                    Text(error).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if model.selectedSafariTarget != nil && !model.selectedSafariTabIsAvailable {
                    Text("Saved tab could not be matched after reloading. Choose it again from the refreshed list.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text("Playlist settings").font(.subheadline.weight(.semibold))
                Picker("Profile", selection: Binding(
                    get: { model.editingProfile },
                    set: { model.preparePlaylistEditor(for: $0) }
                )) {
                    ForEach(Profile.allCases) { profile in Text(profile.rawValue).tag(profile) }
                }
                Picker("Music app", selection: Binding(
                    get: { model.editingProvider },
                    set: { model.setEditingProvider($0) }
                )) {
                    ForEach(MusicProvider.allCases) { provider in Text(provider.rawValue).tag(provider) }
                }
                if model.editingProvider == .appleMusic {
                    Picker("Playlist", selection: $model.selectedMusicPlaylist) {
                        ForEach(model.availableMusicPlaylists, id: \.self) { playlist in
                            Text(playlist).tag(playlist)
                        }
                        if !model.selectedMusicPlaylist.isEmpty && !model.availableMusicPlaylists.contains(model.selectedMusicPlaylist) {
                            Text("\(model.selectedMusicPlaylist) (not found in Music)").tag(model.selectedMusicPlaylist)
                        }
                    }
                    .disabled(model.availableMusicPlaylists.isEmpty || model.isLoadingMusicPlaylists)

                    if model.isLoadingMusicPlaylists {
                        ProgressView("Loading playlists from Music…").controlSize(.small)
                    } else if let error = model.musicPlaylistError {
                        HStack(alignment: .firstTextBaseline) {
                            Text(error).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Reload") { Task { await model.loadMusicPlaylists() } }
                        }
                    }
                } else {
                    TextField("Paste Spotify playlist URL or URI", text: $model.editingPlaylist)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: .infinity)
                }
                HStack {
                    Button("Save playlist") { model.savePlaylistEditor() }
                        .disabled(model.editingProvider == .appleMusic
                                  ? model.selectedMusicPlaylist.isEmpty || model.isLoadingMusicPlaylists
                                  : model.editingPlaylist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if !model.editorNotice.isEmpty {
                    Text(model.editorNotice).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            HStack {
                Button(model.isSuspended ? "Resume" : "Pause") { model.toggleSuspended() }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(16)
        .frame(width: 380, alignment: .leading)
    }
}
