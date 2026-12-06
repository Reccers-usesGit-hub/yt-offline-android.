import AVFoundation
import AVKit
import Combine
import SwiftUI
import UIKit

// MARK: - Model

@MainActor
final class PlayerModel: ObservableObject {
    let player = AVPlayer()
    var onEnd: (() -> Void)?

    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var playing = false
    @Published private(set) var buffering = false
    @Published private(set) var ended = false
    @Published private(set) var speed: Float = 1
    @Published private(set) var caption: String?
    @Published private(set) var tracks: [SubTrack] = []
    @Published private(set) var subsOn: Bool
    @Published private(set) var subsLang: String
    /// Repeat the current video (goes back to off for the next one).
    @Published var loop = false

    private var cues: [Cue] = []
    private var video: Video?
    private var saver: Any?
    private var ticker: Any?
    private var endObserver: NSObjectProtocol?
    private var bag = Set<AnyCancellable>()
    private var loadToken = 0

    init() {
        subsOn = UserDefaults.standard.bool(forKey: "subsOn")
        subsLang = UserDefaults.standard.string(forKey: "subsLang") ?? ""
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] s in
                guard let self else { return }
                self.playing = s != .paused
                self.buffering = s == .waitingToPlayAtSpecifiedRate
            }
            .store(in: &bag)
    }

    var selectedTrack: SubTrack? { subsOn ? chosenTrack() : nil }

    // MARK: loading

    func load(_ v: Video) async {
        save()
        removeObservers()
        loadToken += 1
        let token = loadToken
        video = v
        loop = false
        ended = false
        time = 0
        duration = v.duration
        caption = nil
        tracks = v.subtitles ?? []
        applySubtitles()

        guard let asset = try? await Media.asset(for: v), token == loadToken else { return }
        let length = Media.realLength(v, files: [(try? await asset.load(.duration).seconds) ?? 0])
        guard token == loadToken else { return }
        if length > 0 { duration = length }

        let item = AVPlayerItem(asset: asset)
        if length > 0 { item.forwardPlaybackEndTime = CMTime(seconds: length, preferredTimescale: 600) }
        player.replaceCurrentItem(with: item)
        let start = Store.shared.position(v.id)
        if start > 0, start < max(length - 3, 0) {
            await player.seek(to: CMTime(seconds: start, preferredTimescale: 600))
            time = start
        }
        guard token == loadToken else { return }
        player.defaultRate = speed
        player.play()

        saver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 1), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.save() }
        }
        ticker = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        let id = v.id
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finished(id) }
        }
    }

    private func tick(_ t: Double) {
        guard t.isFinite else { return }
        let c = duration > 0 ? min(t, duration) : t
        if abs(c - time) > 0.05 { time = c }
        updateCaption(c)
    }

    private func finished(_ id: String) {
        if loop {
            seek(to: 0)
            player.play()
            return
        }
        let d = duration
        Store.shared.setPosition(id, d, duration: d)
        ended = true
        time = d
        onEnd?()
    }

    // MARK: controls

    func togglePlay() {
        // Ask the player itself, not our copy of its state, so pause always does what it says.
        let paused = player.timeControlStatus == .paused
        if ended {
            seek(to: 0)
            player.play()
        } else if paused {
            if duration > 0, player.currentTime().seconds >= duration - 0.15 { seek(to: 0) }
            player.play()
        } else {
            player.pause()
            playing = false
            buffering = false
        }
    }

    func seek(to seconds: Double) {
        let t = max(0, duration > 0 ? min(seconds, duration) : seconds)
        ended = false
        time = t
        updateCaption(t)
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(_ by: Double) {
        let target = time + by
        if duration > 0, target >= duration - 0.2 {
            seek(to: max(0, duration - 0.3))
        } else {
            seek(to: target)
        }
    }

    func setSpeed(_ s: Float) {
        speed = s
        player.defaultRate = s
        if playing { player.rate = s }
    }

    // MARK: subtitles

    /// The one button: on/off. If there's nothing to show it stays off.
    func toggleSubtitles() {
        setSubtitles(on: !subsOn)
    }

    func setSubtitles(on: Bool) {
        subsOn = on && !tracks.isEmpty
        UserDefaults.standard.set(on, forKey: "subsOn")
        applySubtitles()
    }

    func pick(_ t: SubTrack) {
        subsLang = t.lang
        subsOn = true
        UserDefaults.standard.set(t.lang, forKey: "subsLang")
        UserDefaults.standard.set(true, forKey: "subsOn")
        applySubtitles(prefer: t)
    }

    /// The track to show: the language you picked last, else this device's language, else any.
    private func chosenTrack() -> SubTrack? {
        guard !tracks.isEmpty else { return nil }
        let want = (subsLang.isEmpty ? (Locale.current.language.languageCode?.identifier ?? "en") : subsLang).lowercased()
        func base(_ t: SubTrack) -> String { String(t.lang.lowercased().prefix { $0 != "-" }) }
        let w = String(want.prefix { $0 != "-" })
        return tracks.first { !$0.auto && base($0) == w }
            ?? tracks.first { base($0) == w }
            ?? tracks.first { !$0.auto && base($0) == "en" }
            ?? tracks.first
    }

    private func applySubtitles(prefer: SubTrack? = nil) {
        cues = []
        if subsOn, let v = video, let t = prefer ?? chosenTrack(),
           let d = try? Data(contentsOf: Store.dir(v.id).appendingPathComponent(t.file)) {
            cues = VTT.parse(d)
        }
        caption = nil
        updateCaption(time)
    }

    private func updateCaption(_ t: Double) {
        let c = (cues.isEmpty || !t.isFinite) ? nil : VTT.cue(at: t, in: cues)
        if c != caption { caption = c }
    }

    // MARK: saving + cleanup

    func save() {
        guard let id = video?.id, player.currentItem != nil else { return }
        let t = player.currentTime().seconds
        guard t.isFinite else { return }
        Store.shared.setPosition(id, t, duration: duration > 0 ? duration : (Store.shared.get(id)?.duration ?? 0))
    }

    func stop() {
        save()
        player.pause()
        removeObservers()
        loadToken += 1
        video = nil
    }

    private func removeObservers() {
        if let t = saver { player.removeTimeObserver(t); saver = nil }
        if let t = ticker { player.removeTimeObserver(t); ticker = nil }
        if let e = endObserver { NotificationCenter.default.removeObserver(e); endObserver = nil }
    }
}

// MARK: - Picture layer

/// Hands the picture layer to the controls so Picture in Picture can use it.
final class PiPHolder {
    var layer: AVPlayerLayer? {
        didSet {
            guard let layer, layer !== oldValue, AVPictureInPictureController.isPictureInPictureSupported() else { return }
            let c = AVPictureInPictureController(playerLayer: layer)
            c?.canStartPictureInPictureAutomaticallyFromInline = true
            controller = c
        }
    }
    private(set) var controller: AVPictureInPictureController?
    var supported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    func toggle() {
        guard let c = controller else { return }
        if c.isPictureInPictureActive { c.stopPictureInPicture() } else { c.startPictureInPicture() }
    }
}

private final class LayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let holder: PiPHolder

    func makeUIView(context: Context) -> UIView {
        let v = LayerView()
        v.backgroundColor = .black
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        holder.layer = v.playerLayer
        return v
    }

    func updateUIView(_ v: UIView, context: Context) {
        if let l = (v as? LayerView)?.playerLayer, l.player !== player { l.player = player }
    }
}

// MARK: - Player with its own controls

struct PlayerScreen: View {
    @ObservedObject var model: PlayerModel
    var title: String
    var fullscreen: Bool
    /// Keyboard shortcuts (iPad keyboards) are only listened to by the player you can see.
    var shortcuts: Bool = true
    var onFullscreen: () -> Void

    @State private var pip = PiPHolder()
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var scrub: Double?
    @State private var flash: Flash?
    @State private var lastTap: (time: Date, forward: Bool, wasShowing: Bool)?

    private struct Flash: Equatable {
        let id = UUID()
        let forward: Bool
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                PlayerSurface(player: model.player, holder: pip)

                if let c = model.caption {
                    CaptionText(text: c, height: geo.size.height)
                        .frame(maxWidth: geo.size.width * 0.88)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, showControls ? max(66, geo.size.height * 0.2) : 16)
                        .allowsHitTesting(false)
                        .animation(.easeOut(duration: 0.2), value: showControls)
                }

                // Tap to show/hide the controls; double-tap the left or right half to jump 10 s.
                HStack(spacing: 0) {
                    tapZone(forward: false)
                    tapZone(forward: true)
                }

                if let f = flash {
                    SkipFlash(forward: f.forward)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: f.forward ? .trailing : .leading)
                        .padding(.horizontal, geo.size.width * 0.12)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                controls(geo.size)
                    .opacity(showControls ? 1 : 0)
                    .allowsHitTesting(showControls)
                    .animation(.easeInOut(duration: 0.2), value: showControls)

                if model.buffering && !showControls {
                    ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false)
                }

                if shortcuts { keyboard }
            }
            .clipped()
        }
        .statusBarHidden(fullscreen)
        .onChange(of: model.playing) { _, _ in scheduleHide() }
        .onAppear { scheduleHide() }
        .onDisappear { hideTask?.cancel() }
    }

    // MARK: gestures

    /// A single tap reacts at once. A second tap on the same side within a third of a second
    /// counts as a double-tap: it skips 10 s and puts the controls back as they were.
    private func tapZone(forward: Bool) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                let now = Date()
                if let l = lastTap, l.forward == forward, now.timeIntervalSince(l.time) < 0.33 {
                    lastTap = nil
                    withAnimation(.easeInOut(duration: 0.15)) { showControls = l.wasShowing }
                    model.skip(forward ? 10 : -10)
                    let f = Flash(forward: forward)
                    withAnimation(.easeOut(duration: 0.15)) { flash = f }
                    Task {
                        try? await Task.sleep(nanoseconds: 600_000_000)
                        if flash == f { withAnimation(.easeIn(duration: 0.2)) { flash = nil } }
                    }
                    scheduleHide()
                } else {
                    lastTap = (now, forward, showControls)
                    withAnimation(.easeInOut(duration: 0.15)) { showControls.toggle() }
                    scheduleHide()
                }
            }
    }

    private func bump() {
        showControls = true
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard showControls, model.playing else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled, scrub == nil { withAnimation { showControls = false } }
        }
    }

    // MARK: controls

    private func controls(_ size: CGSize) -> some View {
        let compact = size.width < 520
        return ZStack {
            VStack {
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 90)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 150)
            }
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if fullscreen {
                        roundButton("chevron.down", label: "Close full screen") { onFullscreen() }
                    }
                    if fullscreen {
                        Text(title).font(.headline).foregroundStyle(.white).lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14).padding(.top, 10)

                Spacer()

                HStack(spacing: compact ? 26 : 44) {
                    roundButton("gobackward.10", label: "Back 10 seconds", size: compact ? 38 : 46) { model.skip(-10); bump() }
                    bigPlay(compact ? 62 : 76)
                    roundButton("goforward.10", label: "Forward 10 seconds", size: compact ? 38 : 46) { model.skip(10); bump() }
                }

                Spacer()

                VStack(spacing: 6) {
                    Scrubber(
                        value: scrub ?? model.time,
                        total: model.duration,
                        onChange: { scrub = $0; showControls = true; hideTask?.cancel() },
                        onEnd: { v in model.seek(to: v); scrub = nil; scheduleHide() }
                    )
                    HStack(spacing: compact ? 6 : 10) {
                        Text("\(Fmt.clock(scrub ?? model.time)) / \(Fmt.clock(model.duration))")
                            .font(.footnote.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white)
                        Spacer()
                        loopButton
                        subtitleButton
                        speedButton
                        if pip.supported { smallButton("pip.enter", label: "Picture in Picture") { pip.toggle() } }
                        smallButton(fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                    label: fullscreen ? "Exit full screen" : "Full screen") { onFullscreen() }
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 10)
                .simultaneousGesture(TapGesture().onEnded { scheduleHide() })
            }
        }
    }

    private func bigPlay(_ d: CGFloat) -> some View {
        Button {
            model.togglePlay(); bump()
        } label: {
            ZStack {
                if model.buffering {
                    ProgressView().controlSize(.large).tint(.white)
                } else {
                    Image(systemName: model.ended ? "arrow.counterclockwise" : (model.playing ? "pause.fill" : "play.fill"))
                        .font(.system(size: d * 0.42, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(x: (!model.playing && !model.ended) ? d * 0.03 : 0)
                }
            }
            .frame(width: d, height: d)
            .glass(Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.playing ? "Pause" : "Play")
    }

    private func roundButton(_ icon: String, label: String, size: CGFloat = 40, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .glass(Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func smallButton(_ icon: String, label: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: { action(); bump() }) { smallIcon(icon, on: on) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }

    private func smallIcon(_ icon: String, on: Bool = false) -> some View {
        ZStack {
            Color.clear.frame(width: 46, height: 40).glass(Capsule(), interactive: true)
            if on { Capsule().fill(Color.white).frame(width: 46, height: 40) }
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(on ? Color.black : Color.white)
        }
        .frame(width: 46, height: 40)
        .contentShape(Capsule())
    }

    private var loopButton: some View {
        smallButton("repeat", label: model.loop ? "Loop on" : "Loop off", on: model.loop) {
            model.loop.toggle()
        }
        .accessibilityValue(model.loop ? "On" : "Off")
    }

    /// Tap: subtitles on/off. Touch and hold: pick a language.
    private var subtitleButton: some View {
        let has = !model.tracks.isEmpty
        return Menu {
            Button { model.setSubtitles(on: false) } label: {
                if !model.subsOn { Label("Off", systemImage: "checkmark") } else { Text("Off") }
            }
            ForEach(model.tracks, id: \.self) { t in
                Button { model.pick(t) } label: {
                    if model.selectedTrack == t { Label(t.label, systemImage: "checkmark") } else { Text(t.label) }
                }
            }
        } label: {
            smallIcon(model.subsOn ? "captions.bubble.fill" : "captions.bubble", on: model.subsOn)
        } primaryAction: {
            if has { model.toggleSubtitles() }
            bump()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .opacity(has ? 1 : 0.4)
        .disabled(!has)
        .accessibilityLabel(model.subsOn ? "Subtitles on" : "Subtitles off")
    }

    private var speedButton: some View {
        Menu {
            ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { s in
                Button { model.setSpeed(s) } label: {
                    if model.speed == s { Label(Self.speedName(s), systemImage: "checkmark") } else { Text(Self.speedName(s)) }
                }
            }
        } label: {
            Text(Self.speedName(model.speed))
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(minWidth: 38).frame(height: 34)
                .padding(.horizontal, 4)
                .glass(Capsule(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Playback speed")
    }

    private static func speedName(_ s: Float) -> String {
        s == 1 ? "1×" : (String(format: "%g", s) + "×")
    }

    // MARK: keyboard (iPad)

    private var keyboard: some View {
        Group {
            Button("") { model.togglePlay(); bump() }.keyboardShortcut(.space, modifiers: [])
            Button("") { model.skip(-5); bump() }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { model.skip(5); bump() }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { model.skip(-10); bump() }.keyboardShortcut("j", modifiers: [])
            Button("") { model.skip(10); bump() }.keyboardShortcut("l", modifiers: [])
            Button("") { model.toggleSubtitles(); bump() }.keyboardShortcut("c", modifiers: [])
            Button("") { model.loop.toggle(); bump() }.keyboardShortcut("r", modifiers: [])
            Button("") { onFullscreen() }.keyboardShortcut("f", modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
    }
}

private struct CaptionText: View {
    let text: String
    let height: CGFloat

    var body: some View {
        Text(text)
            .font(.system(size: max(14, min(30, height * 0.055)), weight: .medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.black.opacity(0.72)))
    }
}

private struct SkipFlash: View {
    let forward: Bool
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: forward ? "goforward.10" : "gobackward.10").font(.system(size: 30, weight: .semibold))
            Text(forward ? "+10 s" : "−10 s").font(.footnote.weight(.semibold))
        }
        .foregroundStyle(.white)
        .padding(18)
        .background(Circle().fill(.black.opacity(0.45)))
    }
}

/// Our own seek bar: drag anywhere on it.
private struct Scrubber: View {
    let value: Double
    let total: Double
    let onChange: (Double) -> Void
    let onEnd: (Double) -> Void
    @Environment(\.palette) private var p
    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            let w = max(1, g.size.width)
            let f = total > 0 ? min(1, max(0, value / total)) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3)).frame(height: dragging ? 7 : 4)
                Capsule().fill(p.accent).frame(width: w * f, height: dragging ? 7 : 4)
                Circle().fill(.white)
                    .frame(width: dragging ? 20 : 14, height: dragging ? 20 : 14)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .offset(x: w * f - (dragging ? 10 : 7))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { d in
                        dragging = true
                        onChange(total * Double(min(1, max(0, d.location.x / w))))
                    }
                    .onEnded { d in
                        dragging = false
                        onEnd(total * Double(min(1, max(0, d.location.x / w))))
                    }
            )
            .animation(.easeOut(duration: 0.12), value: dragging)
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("Seek")
        .accessibilityValue("\(Fmt.clock(value)) of \(Fmt.clock(total))")
        .accessibilityAdjustableAction { dir in
            onEnd(max(0, min(total, value + (dir == .increment ? 10 : -10))))
        }
    }
}

extension Fmt {
    /// 0:07, 12:34, 1:02:03 (also for 0 seconds).
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.isFinite ? seconds : 0))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}
