import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@main
struct MotionPlayerApp: App {
    var body: some Scene {
        WindowGroup {
            PlayerView()
                .frame(minWidth: 860, minHeight: 600)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
    }
}

@MainActor
final class PlayerModel: ObservableObject {
    @Published var title = "还没有选择音频"
    @Published var artist = "MP3 · WAV · M4A · AAC · AIFF 等常见格式"
    @Published var duration: TimeInterval = 0
    @Published var currentTime: TimeInterval = 0
    @Published var isPlaying = false
    @Published var waveform: [CGFloat] = Array(repeating: 0.08, count: 320)
    @Published var fileURL: URL?
    @Published var errorMessage: String?

    private var player: AVAudioPlayer?
    private var timer: Timer?

    func chooseFile() {
        let panel = NSOpenPanel()
        let commonExtensions = ["mp3", "wav", "m4a", "aac", "aiff", "aif", "caf", "flac"]
        panel.allowedContentTypes = commonExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "打开音频"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url)
    }

    func load(_ url: URL) {
        do {
            let nextPlayer = try AVAudioPlayer(contentsOf: url)
            nextPlayer.prepareToPlay()
            player?.stop()
            player = nextPlayer
            fileURL = url
            title = url.deletingPathExtension().lastPathComponent
            artist = url.pathExtension.uppercased() + " 音频文件"
            duration = nextPlayer.duration
            currentTime = 0
            isPlaying = false
            errorMessage = nil
            waveform = Self.makeWaveform(url: url, bars: 320)
        } catch {
            errorMessage = "无法打开此音频：\(error.localizedDescription)"
        }
    }

    func togglePlayback() {
        guard let player else { chooseFile(); return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if currentTime >= duration { player.currentTime = 0; currentTime = 0 }
            isPlaying = player.play()
        }
    }

    func seek(to time: TimeInterval) {
        let clamped = min(max(0, time), duration)
        player?.currentTime = clamped
        currentTime = clamped
        if isPlaying, player?.isPlaying == false { isPlaying = player?.play() ?? false }
    }

    func skip(_ delta: TimeInterval) { seek(to: currentTime + delta) }

    func startClock() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
                if !player.isPlaying && self.isPlaying { self.isPlaying = false }
            }
        }
    }

    private static func makeWaveform(url: URL, bars: Int) -> [CGFloat] {
        var peaks = Array(repeating: Float(0), count: bars)
        guard let file = try? AVAudioFile(forReading: url) else { return peaks.map { CGFloat(max($0, 0.04)) } }
        let total = Int(file.length)
        guard total > 0 else { return peaks.map { _ in 0.04 } }
        let chunkSize: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkSize) else {
            return peaks.map { _ in 0.04 }
        }
        var offset = 0
        while offset < total {
            let frames = AVAudioFrameCount(min(Int(chunkSize), total - offset))
            guard (try? file.read(into: buffer, frameCount: frames)) != nil,
                  let channels = buffer.floatChannelData else { break }
            let count = Int(buffer.frameLength)
            guard count > 0 else { break }
            let channelCount = Int(buffer.format.channelCount)
            for frame in 0..<count {
                let bucket = min(bars - 1, (offset + frame) * bars / total)
                var amplitude: Float = 0
                for channel in 0..<channelCount { amplitude = max(amplitude, abs(channels[channel][frame])) }
                peaks[bucket] = max(peaks[bucket], amplitude)
            }
            offset += count
            if count == 0 { break }
        }
        let maxPeak = max(peaks.max() ?? 0, 0.001)
        return peaks.map { CGFloat(max(0.07, pow($0 / maxPeak, 0.72))) }
    }
}

struct PlayerView: View {
    @StateObject private var model = PlayerModel()
    @State private var scrubbing = false

    private let accent = Color(red: 0.47, green: 0.91, blue: 0.72)

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.075, green: 0.09, blue: 0.105), Color(red: 0.035, green: 0.045, blue: 0.055)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                header
                Spacer(minLength: 24)
                artwork
                trackInfo
                Spacer(minLength: 28)
                transport
                timeline
            }
            .padding(.horizontal, 44)
            .padding(.top, 22)
            .padding(.bottom, 24)
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: model.startClock)
        .alert("播放错误", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("好", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }

    private var header: some View {
        HStack {
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 34, height: 34)
                    .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 1) {
                    Text("MOTION PLAYER").font(.system(size: 11, weight: .bold, design: .rounded)).tracking(1.6).foregroundStyle(.white.opacity(0.9))
                    Text("AUDIO WORKSPACE").font(.system(size: 9, weight: .medium)).tracking(1.3).foregroundStyle(.white.opacity(0.38))
                }
            }
            Spacer()
            Button(action: model.chooseFile) {
                Label("选择音频", systemImage: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .padding(.horizontal, 15).padding(.vertical, 9)
                    .background(Color.white.opacity(0.07), in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.09), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    private var artwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28)
                .fill(LinearGradient(colors: [Color(red: 0.16, green: 0.33, blue: 0.31), Color(red: 0.09, green: 0.14, blue: 0.18), Color(red: 0.2, green: 0.14, blue: 0.29)], startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().fill(accent.opacity(0.12)).frame(width: 210, height: 210).blur(radius: 25).offset(x: -40, y: 30)
            Image(systemName: "waveform")
                .font(.system(size: 64, weight: .ultraLight))
                .foregroundStyle(LinearGradient(colors: [accent, Color(red: 0.66, green: 0.72, blue: 1)], startPoint: .leading, endPoint: .trailing))
                .shadow(color: accent.opacity(0.4), radius: 28)
            if model.isPlaying {
                EqualizerMark(color: accent).frame(width: 42, height: 28).offset(y: 68)
            }
        }
        .frame(width: 230, height: 230)
        .clipShape(RoundedRectangle(cornerRadius: 28))
        .overlay(RoundedRectangle(cornerRadius: 28).stroke(Color.white.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.32), radius: 32, y: 18)
        .padding(.bottom, 30)
    }

    private var trackInfo: some View {
        VStack(spacing: 8) {
            Text(model.title).font(.system(size: 22, weight: .semibold)).foregroundStyle(.white.opacity(0.94)).lineLimit(1)
            Text(model.artist).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
        }
    }

    private var transport: some View {
        HStack(spacing: 27) {
            Button { model.skip(-10) } label: { Image(systemName: "gobackward.10").font(.system(size: 19, weight: .regular)).foregroundStyle(.white.opacity(0.58)) }
                .buttonStyle(.plain)
            Button(action: model.togglePlayback) {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color(red: 0.045, green: 0.08, blue: 0.07))
                    .offset(x: model.isPlaying ? 0 : 1)
                    .frame(width: 58, height: 58)
                    .background(accent, in: Circle())
                    .shadow(color: accent.opacity(0.2), radius: 18, y: 6)
            }.buttonStyle(.plain)
            Button { model.skip(10) } label: { Image(systemName: "goforward.10").font(.system(size: 19, weight: .regular)).foregroundStyle(.white.opacity(0.58)) }
                .buttonStyle(.plain)
        }
        .padding(.bottom, 28)
    }

    private var timeline: some View {
        VStack(spacing: 13) {
            HStack {
                Text("WAVEFORM").font(.system(size: 9, weight: .bold)).tracking(1.5).foregroundStyle(.white.opacity(0.38))
                Spacer()
                Text("DRAG TO SEEK").font(.system(size: 9, weight: .medium)).tracking(1.2).foregroundStyle(.white.opacity(0.28))
            }
            GeometryReader { proxy in
                let progress = model.duration > 0 ? min(1, model.currentTime / model.duration) : 0
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.035))
                    HStack(spacing: 2) {
                        ForEach(Array(model.waveform.enumerated()), id: \.offset) { index, level in
                            let fraction = CGFloat(index) / CGFloat(max(model.waveform.count - 1, 1))
                            Capsule().fill(fraction <= progress ? accent.opacity(0.92) : Color.white.opacity(0.23))
                                .frame(maxWidth: .infinity)
                                .frame(height: max(3, level * 72))
                        }
                    }
                    .padding(.horizontal, 13)
                    Rectangle().fill(accent.opacity(0.12)).frame(width: max(0, proxy.size.width * progress)).allowsHitTesting(false)
                    Rectangle().fill(accent).frame(width: 2).overlay(alignment: .top) {
                        RoundedRectangle(cornerRadius: 3).fill(accent).frame(width: 10, height: 10).offset(y: -3)
                    }.offset(x: min(max(0, proxy.size.width * progress - 1), proxy.size.width - 2))
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.07), lineWidth: 1))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        scrubbing = true
                        let ratio = min(max(value.location.x / proxy.size.width, 0), 1)
                        model.seek(to: model.duration * ratio)
                    }
                    .onEnded { _ in scrubbing = false })
            }
            .frame(height: 92)
            HStack {
                Text(formatTime(model.currentTime)).foregroundStyle(accent.opacity(0.92))
                Spacer()
                Text(formatTime(model.duration)).foregroundStyle(.white.opacity(0.38))
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
        }
        .padding(16)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.white.opacity(0.06), lineWidth: 1))
    }

    private func formatTime(_ time: TimeInterval) -> String {
        guard time.isFinite else { return "00:00" }
        return String(format: "%02d:%02d", Int(time) / 60, Int(time) % 60)
    }
}

struct EqualizerMark: View {
    let color: Color
    @State private var animate = false
    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            ForEach(0..<5) { index in
                Capsule().fill(color.opacity(0.85)).frame(width: 3, height: animate ? CGFloat(7 + (index * 7) % 19) : CGFloat(6 + (index * 3) % 10))
                    .animation(.easeInOut(duration: 0.45 + Double(index) * 0.13).repeatForever(autoreverses: true), value: animate)
            }
        }
        .onAppear { animate = true }
    }
}
