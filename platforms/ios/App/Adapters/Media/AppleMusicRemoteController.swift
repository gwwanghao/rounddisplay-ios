import AVFoundation
import Foundation
import MediaPlayer
import UIKit

/// The media projection sent to the round display.  It intentionally models
/// only state that Apple's public system-music API can read reliably.
struct PhoneMediaState: Equatable, Sendable {
    var connected = false
    var playing = false
    var trackToken: UInt32 = 0
    var positionSeconds: UInt16 = 0
    var durationSeconds: UInt16 = 0
    var sourceName = "APPLE MUSIC"
    var trackTitle = "尚未播放"
    var artistName = ""
    var artworkRGB565: Data?

    // Apple does not expose a public API for changing the Apple Music
    // favourite state of the Music app's current item.
    var likeAvailable = false
    var liked = false
    var previousLyric = ""
    var currentLyric = ""
    var nextLyric = ""
}

private struct MusicLyricLine: Sendable {
    let seconds: TimeInterval
    let text: String
}

/// 按当前曲目缓存歌词；联网和解析由任务挂起完成，切歌立即作废旧任务。
@MainActor
private final class MusicLyricsService {
    var onUpdate: (() -> Void)?
    /// 认曲用「歌名+歌手」而不是 trackToken：网易云、汽水这类第三方播放器的镜像
    /// 曲目每次读到的 persistentID 都可能变，token 一变就等于重新联网匹配，圆屏
    /// 于是每隔一会闪一次「正在匹配歌词」。
    private var identity = ""
    private var lines: [MusicLyricLine] = []
    private var emptyText = ""
    private var fetchTask: Task<Void, Never>?
    /// 上一帧真正送出去的三行，用来在镜像读空的那一两拍上顶住，不让画面跳回第一句。
    private var lastShown = ("", "", "")
    /// 连续读不到曲目的拍数，超过阈值才认定真的停了，别把切歌的抖动当停播。
    private var blankSamples = 0

    func apply(to input: PhoneMediaState) -> PhoneMediaState {
        var state = input
        let title = state.trackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = state.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        let usable = state.connected && state.trackToken != 0 && !title.isEmpty
            && title != "尚未播放"
        guard usable else {
            blankSamples += 1
            if !state.connected || blankSamples >= 8 { reset() }
            state.previousLyric = lastShown.0
            state.currentLyric = lastShown.1
            state.nextLyric = lastShown.2
            return state
        }
        blankSamples = 0
        let key = Self.normalize("\(title)\u{1f}\(artist)")
        if key != identity {
            identity = key
            lines = []
            emptyText = "正在匹配歌词"
            lastShown = ("", "", "")
            fetchTask?.cancel()
            let duration = state.durationSeconds
            fetchTask = Task { [weak self] in
                let fetched = await Self.fetch(title: title, artist: artist,
                                               durationSeconds: duration)
                guard !Task.isCancelled, let self, self.identity == key else { return }
                self.lines = fetched
                self.emptyText = fetched.isEmpty ? "暂无匹配歌词" : ""
                Diag.log("lyrics lines=\(fetched.count) title=\(title)")
                self.onUpdate?()
            }
        }
        state.previousLyric = ""
        state.currentLyric = emptyText
        state.nextLyric = ""
        guard !lines.isEmpty else { return state }
        let position = Double(state.positionSeconds) + 0.15
        let index = lines.lastIndex { $0.seconds <= position } ?? 0
        let shown = (index > 0 ? lines[index - 1].text : "",
                     lines[index].text,
                     index + 1 < lines.count ? lines[index + 1].text : "")
        lastShown = shown
        state.previousLyric = shown.0
        state.currentLyric = shown.1
        state.nextLyric = shown.2
        return state
    }

    private func reset() {
        blankSamples = 0
        identity = ""
        lines = []
        emptyText = ""
        lastShown = ("", "", "")
        fetchTask?.cancel()
        fetchTask = nil
    }

    private static func fetch(title: String, artist: String,
                              durationSeconds: UInt16) async -> [MusicLyricLine] {
        if let lines = try? await fetchNetEase(title: title, artist: artist,
                                               durationSeconds: durationSeconds),
           !lines.isEmpty {
            return lines
        }
        guard !Task.isCancelled else { return [] }
        if let lines = try? await fetchLrcLib(title: title, artist: artist,
                                              durationSeconds: durationSeconds) {
            return lines
        }
        return []
    }

    private static func fetchNetEase(title: String, artist: String,
                                     durationSeconds: UInt16) async throws -> [MusicLyricLine] {
        var search = URLComponents(string: "https://music.163.com/api/search/get")!
        search.queryItems = [
            URLQueryItem(name: "s", value: "\(title) \(artist)"),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        let searchData = try await request(search.url!, referer: "https://music.163.com")
        guard let root = try JSONSerialization.jsonObject(with: searchData) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]], !songs.isEmpty
        else { return [] }
        // 只按时长挑最近的一条经常选中翻唱/伴奏，而这类条目的歌词文件整篇是
        // 制作名单，圆屏就一直显示「作词/作曲」。现在先要求歌手名对得上，再比时长。
        let targetMs = Double(durationSeconds) * 1000
        let wantArtist = normalize(artist)
        let song = songs.min { lhs, rhs in
            searchScore(lhs, targetMs: targetMs, wantArtist: wantArtist)
                < searchScore(rhs, targetMs: targetMs, wantArtist: wantArtist)
        } ?? songs[0]
        guard let id = (song["id"] as? NSNumber)?.int64Value else { return [] }
        var lyric = URLComponents(string: "https://music.163.com/api/song/lyric")!
        lyric.queryItems = [
            URLQueryItem(name: "id", value: String(id)),
            URLQueryItem(name: "lv", value: "1"),
            URLQueryItem(name: "kv", value: "1"),
            URLQueryItem(name: "tv", value: "1"),
        ]
        let data = try await request(lyric.url!, referer: "https://music.163.com")
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let lrc = root["lrc"] as? [String: Any],
              let text = lrc["lyric"] as? String
        else { return [] }
        return parse(text)
    }

    private static func fetchLrcLib(title: String, artist: String,
                                    durationSeconds: UInt16) async throws -> [MusicLyricLine] {
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        components.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
            URLQueryItem(name: "duration", value: String(durationSeconds)),
        ]
        let data = try await request(components.url!, referer: nil)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = root["syncedLyrics"] as? String
        else { return [] }
        return parse(text)
    }

    private static func request(_ url: URL, referer: String?) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("MotoGPS/1.0", forHTTPHeaderField: "User-Agent")
        if let referer { request.setValue(referer, forHTTPHeaderField: "Referer") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200 ..< 300).contains(http.statusCode), data.count <= 512 * 1024
        else { throw URLError(.badServerResponse) }
        return data
    }

    private static func parse(_ text: String) -> [MusicLyricLine] {
        var result: [MusicLyricLine] = []
        for raw in text.components(separatedBy: .newlines) {
            var rest = Substring(raw)
            var timestamps: [TimeInterval] = []
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = rest.dropFirst().prefix { $0 != "]" }
                let parts = tag.split(separator: ":")
                if parts.count == 2, let minutes = Double(parts[0]),
                   let seconds = Double(parts[1]) {
                    timestamps.append(minutes * 60 + seconds)
                }
                rest = rest[rest.index(after: close)...]
            }
            let line = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            // 12-18 用户反馈「圆屏只显示作词作曲、没有歌词」：网易云与 LRCLIB 的
            // 歌词文件开头就是制作名单（作词 : 周杰伦 / 曲：周杰伦 / 编曲：…），
            // 翻唱条目更是整篇只有名单。这类行不是歌词，解析阶段直接丢掉。
            guard !isCreditLine(line) else { continue }
            for timestamp in timestamps where timestamp >= 0 {
                result.append(MusicLyricLine(seconds: timestamp, text: line))
                if result.count >= 500 { return result.sorted { $0.seconds < $1.seconds } }
            }
        }
        return result.sorted { $0.seconds < $1.seconds }
    }

    /// 制作名单行的关键词表（冒号左侧、去空格与标点后小写比较）。只按整词匹配，
    /// 避免把「歌曲」这类正常歌词误删。
    private static let creditKeys: Set<String> = [
        "作词", "作詞", "作曲", "编曲", "編曲", "作词作曲", "作詞作曲", "词", "詞", "曲",
        "歌词", "歌詞", "歌词制作", "歌詞製作", "制作", "製作", "制作人", "製作人", "配唱",
        "和声", "合声", "和聲", "演唱", "主唱", "原唱", "出品", "发行", "發行", "混音",
        "录音", "錄音", "录音师", "母带", "吉他", "贝斯", "貝斯", "鼓", "弦乐", "监制",
        "監製", "编配", "音乐制作", "program", "programming", "lyrics", "lyric",
        "lyricist", "composer", "arranger", "arranged", "producer", "written",
        "writer", "words", "music", "vocal", "vocals", "choir", "drums", "bass",
        "guitar", "strings", "mixed", "mix", "recorded", "recording", "engineer",
        "op", "sp", "isrc", "lrc", "kp",
    ]

    private static func isCreditLine(_ text: String) -> Bool {
        var head: [Character] = []
        var colon = false
        for character in text {
            if character == ":" || character == "：" {
                colon = true
                break
            }
            head.append(character)
        }
        guard colon else { return false }
        let key = normalize(String(head))
        return !key.isEmpty && key.count <= 12 && creditKeys.contains(key)
    }

    /// 搜索候选打分：时长差（毫秒）为主，歌手名对不上直接加 10 分钟，等于淘汰。
    /// 第三方播放器（汽水、网易云在线曲）有时不下发时长，这时只按歌手筛，
    /// 保留搜索接口自己的相关度顺序，别拿「最短的那条」当答案。
    private static func searchScore(_ song: [String: Any], targetMs: Double,
                                    wantArtist: String) -> Double {
        let duration = (song["duration"] as? NSNumber)?.doubleValue ?? 0
        var score = targetMs > 0 ? abs(duration - targetMs) : 0
        if !wantArtist.isEmpty {
            let matched = songArtistNames(song).contains { name in
                name.contains(wantArtist) || wantArtist.contains(name)
            }
            if !matched { score += 600_000 }
        }
        return score
    }

    /// 网易云搜索结果里歌手名可能出现的位置不止一处，逐个取出来比较。
    private static func songArtistNames(_ song: [String: Any]) -> [String] {
        var names: [String] = []
        if let artists = song["artists"] as? [[String: Any]] {
            names += artists.compactMap { $0["name"] as? String }
        }
        if let artist = song["artist"] as? [String: Any],
           let name = artist["name"] as? String {
            names.append(name)
        }
        if let album = song["album"] as? [String: Any],
           let artist = album["artist"] as? [String: Any],
           let name = artist["name"] as? String {
            names.append(name)
        }
        return names.map(normalize).filter { !$0.isEmpty }
    }

    /// 比较歌名/歌手用的归一化：小写并去掉空白、标点与符号。
    private static func normalize(_ text: String) -> String {
        let dropped = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)
        var output = ""
        for scalar in text.lowercased().unicodeScalars where !dropped.contains(scalar) {
            output.unicodeScalars.append(scalar)
        }
        return output
    }
}

/// Controls only the built-in Music app through
/// MPMusicPlayerController.systemMusicPlayer.
///
/// This is deliberately not presented as a global iOS media remote:
/// MPRemoteCommandCenter receives commands for an app's own player; it cannot
/// inject commands into NetEase Cloud Music or another third-party player.
@MainActor
final class AppleMusicRemoteController: NSObject {
    var onStateChange: ((PhoneMediaState) -> Void)?

    private let player = MPMusicPlayerController.systemMusicPlayer
    private var started = false
    private var artworkToken: UInt32?
    private var cachedArtwork: Data?
    private var artworkAttempt: TimeInterval = 0
    private var progressTask: Task<Void, Never>?
    private let lyricsService = MusicLyricsService()
    private var thirdPartyTask: Task<Void, Never>?
    private var thirdPartySample: (state: PhoneMediaState, updatedUptime: TimeInterval)?
    private var positionIdentity = ""
    private var positionSampled: Double = -1
    private var positionUptime: TimeInterval = 0

    override init() {
        super.init()
        lyricsService.onUpdate = { [weak self] in self?.publishCurrentState() }
    }

    deinit {
        progressTask?.cancel()
        thirdPartyTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        if started {
            player.endGeneratingPlaybackNotifications()
        }
    }

    /// Begins observing Apple Music and requests media-library access once.
    /// The required explanation is supplied by NSAppleMusicUsageDescription.
    func start() {
        guard !started else {
            publishCurrentState()
            return
        }
        started = true
        startThirdPartyMonitoring()
        player.beginGeneratingPlaybackNotifications()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(playerStateDidChange),
            name: .MPMusicPlayerControllerPlaybackStateDidChange,
            object: player
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(playerStateDidChange),
            name: .MPMusicPlayerControllerNowPlayingItemDidChange,
            object: player
        )

        switch MPMediaLibrary.authorizationStatus() {
        case .authorized:
            publishCurrentState()
        case .notDetermined:
            MPMediaLibrary.requestAuthorization { [weak self] _ in
                Task { @MainActor in
                    self?.publishCurrentState()
                }
            }
        case .denied, .restricted:
            publishCurrentState()
        @unknown default:
            publishCurrentState()
        }
    }

    /// Handles the DeviceCommand raw kinds defined by BLE protocol v1.
    /// Like is intentionally unsupported rather than showing a false success.
    func handleDeviceCommand(kind: UInt8) -> BLECommandDisposition {
        if thirdPartyMediaState()?.connected == true {
            return .unsupported
        }
        guard MPMediaLibrary.authorizationStatus() == .authorized else {
            publishCurrentState()
            return .invalidState
        }

        switch kind {
        case 16:
            player.skipToPreviousItem()
        case 17:
            if isActivelyPlaying(player.playbackState) {
                player.pause()
            } else {
                player.play()
            }
        case 18:
            player.skipToNextItem()
        case 19:
            return .unsupported
        default:
            return .unsupported
        }

        // MPMusicPlayerController applies queue changes asynchronously.  Send
        // one immediate acknowledgement projection and one settled projection.
        publishCurrentState()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.publishCurrentState()
        }
        return .accepted
    }

    func publishCurrentState() {
        if let state = thirdPartyMediaState() {
            progressTask?.cancel()
            progressTask = nil
            emit(state)
            return
        }
        let authorized = MPMediaLibrary.authorizationStatus() == .authorized
        guard authorized else {
            artworkToken = nil
            cachedArtwork = nil
            progressTask?.cancel()
            progressTask = nil
            emit(PhoneMediaState(
                connected: false,
                sourceName: "APPLE MUSIC",
                trackTitle: "需要媒体资料库权限"
            ))
            return
        }

        let item = player.nowPlayingItem
        let playing = isPlaybackLive(player.playbackState, item: item)
        let title = item?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = item?.artist?.trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = item?.playbackDuration ?? 0
        let token = Self.trackToken(for: item)
        // 位置外推的基准按歌名+歌手认曲，不能按 trackToken：镜像曲目的
        // persistentID 会变，token 一变就把挂钟基准重置回冻结的系统位置，
        // 歌词永远停在第一句。
        let identity = token == 0 ? ""
            : "\(title ?? "")\u{1f}\(artist ?? "")"
        emit(PhoneMediaState(
            connected: true,
            playing: playing,
            trackToken: token,
            positionSeconds: Self.clampedSeconds(
                resolvedPosition(player.currentPlaybackTime, duration: duration,
                                 identity: identity, playing: playing)
            ),
            durationSeconds: Self.clampedSeconds(duration),
            sourceName: "APPLE MUSIC",
            trackTitle: title?.isEmpty == false ? title! : "尚未播放",
            artistName: artist?.isEmpty == false ? artist! : "",
            artworkRGB565: artwork(for: item, token: token),
            likeAvailable: false,
            liked: false
        ))
        configureProgressUpdates(playing: playing)
    }

    @objc private func playerStateDidChange() {
        publishCurrentState()
    }

    private func configureProgressUpdates(playing: Bool) {
        if !playing {
            progressTask?.cancel()
            progressTask = nil
            return
        }
        guard progressTask == nil else { return }
        progressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.publishCurrentState()
            }
        }
    }

    private func emit(_ state: PhoneMediaState) {
        onStateChange?(lyricsService.apply(to: state))
    }

    private func startThirdPartyMonitoring() {
        guard thirdPartyTask == nil else { return }
        thirdPartyTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.refreshThirdPartySnapshot()
                self.publishCurrentState()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func refreshThirdPartySnapshot() {
        var paths = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
            .map { $0.appendingPathComponent("MotoMediaState.plist") }
        paths.append(URL(fileURLWithPath: "/var/mobile/Documents/MotoMediaState.plist"))
        var newest: (state: PhoneMediaState, updatedUptime: TimeInterval)?
        for url in paths {
            guard let data = try? Data(contentsOf: url),
                  let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                  let dictionary = object as? [String: Any],
                  let updated = (dictionary["updatedUptime"] as? NSNumber)?.doubleValue,
                  updated <= ProcessInfo.processInfo.systemUptime + 1
            else { continue }
            let title = (dictionary["trackTitle"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = (dictionary["artistName"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let source = (dictionary["sourceName"] as? String ?? "手机音乐")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let connected = (dictionary["connected"] as? NSNumber)?.boolValue ?? false
            let usable = connected && !title.isEmpty
            let token = usable ? Self.trackToken(identity: "\(source)\u{1f}\(title)\u{1f}\(artist)") : 0
            let state = PhoneMediaState(
                connected: usable,
                playing: usable && ((dictionary["playing"] as? NSNumber)?.boolValue ?? false),
                trackToken: token,
                positionSeconds: Self.clampedSeconds(
                    (dictionary["positionSeconds"] as? NSNumber)?.doubleValue ?? 0
                ),
                durationSeconds: Self.clampedSeconds(
                    (dictionary["durationSeconds"] as? NSNumber)?.doubleValue ?? 0
                ),
                sourceName: source.isEmpty ? "手机音乐" : source,
                trackTitle: usable ? title : "尚未播放",
                artistName: artist
            )
            if newest == nil || updated > newest!.updatedUptime {
                newest = (state, updated)
            }
        }
        thirdPartySample = newest
    }

    private func thirdPartyMediaState() -> PhoneMediaState? {
        guard let sample = thirdPartySample else { return nil }
        let age = ProcessInfo.processInfo.systemUptime - sample.updatedUptime
        guard age >= -1, age <= 12 else { return nil }
        var state = sample.state
        if state.playing {
            state.positionSeconds = Self.clampedSeconds(
                Double(state.positionSeconds) + max(0, age)
            )
        }
        return state
    }

    private func isActivelyPlaying(_ state: MPMusicPlaybackState) -> Bool {
        state == .playing || state == .seekingForward || state == .seekingBackward
    }

    /// 第三方播放器只把曲目镜像进「正在播放」，systemMusicPlayer 自己的
    /// playbackState 往往还停在 stopped/interrupted。判成没播就不再外推位置，
    /// 歌词于是冻在第一句。本机的 Apple Music 曲目 playbackState 是可信的，
    /// 只有镜像曲目（persistentID == 0）才借「系统里有别的 App 在出声」兜底。
    private func isPlaybackLive(_ state: MPMusicPlaybackState, item: MPMediaItem?) -> Bool {
        if isActivelyPlaying(state) { return true }
        guard let item, item.persistentID == 0 else { return false }
        return AVAudioSession.sharedInstance().otherAudioPlaying
    }

    /// 网易云、汽水这类第三方播放器是通过系统「正在播放」镜像读到标题和时长的，
    /// 但它们的 currentPlaybackTime 经常不往前走。位置一旦固定在 0，歌词就永远停在
    /// 第一句（而第一句通常是制作名单），圆屏看起来就是「只有作词作曲、没有歌词」。
    /// 系统位置有变化时以系统为准；连续不变且确实在播放时按挂钟外推，上限是时长。
    private func resolvedPosition(_ systemSeconds: Double, duration: Double,
                                  identity: String, playing: Bool) -> Double {
        guard systemSeconds.isFinite else { return 0 }
        let now = ProcessInfo.processInfo.systemUptime
        guard playing, !identity.isEmpty else {
            positionIdentity = identity
            positionSampled = systemSeconds
            positionUptime = now
            return systemSeconds
        }
        if identity != positionIdentity || systemSeconds != positionSampled {
            positionIdentity = identity
            positionSampled = systemSeconds
            positionUptime = now
            return systemSeconds
        }
        let estimate = systemSeconds + max(0, now - positionUptime)
        return duration > 0 ? min(estimate, duration) : estimate
    }

    private func artwork(for item: MPMediaItem?, token: UInt32) -> Data? {
        let now = ProcessInfo.processInfo.systemUptime
        if artworkToken != token {
            artworkToken = token
            cachedArtwork = nil
            artworkAttempt = -.infinity
        }
        guard let item, cachedArtwork == nil, now - artworkAttempt >= 5 else { return cachedArtwork }
        artworkAttempt = now
        let size = CGSize(width: RoundDisplayArtwork.side, height: RoundDisplayArtwork.side)
        guard let image = item.artwork?.image(at: size) else { return nil }
        cachedArtwork = RoundDisplayArtwork.pixels(from: image)
        return cachedArtwork
    }

    private static func clampedSeconds(_ value: TimeInterval) -> UInt16 {
        guard value.isFinite, value > 0 else { return 0 }
        return UInt16(clamping: Int(value.rounded()))
    }

    private static func trackToken(for item: MPMediaItem?) -> UInt32 {
        guard let item else { return 0 }
        if item.persistentID != 0 {
            let id = item.persistentID
            let token = UInt32(truncatingIfNeeded: id ^ (id >> 32))
            return token == 0 ? 1 : token
        }
        return trackToken(identity: "\(item.title ?? "")\u{1f}\(item.artist ?? "")")
    }

    private static func trackToken(identity: String) -> UInt32 {
        var value: UInt32 = 2_166_136_261
        for byte in identity.utf8 {
            value ^= UInt32(byte)
            value = value &* 16_777_619
        }
        return value == 0 ? 1 : value
    }
}
