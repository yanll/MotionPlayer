import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import QuartzCore

@main
struct MotionPlayerApp: App {
    @StateObject private var model = PlayerModel()

    var body: some Scene {
        WindowGroup {
            ControlPanelView()
                .environmentObject(model)
                .frame(minWidth: 980, minHeight: 720)
        }
        .defaultSize(width: 1_080, height: 780)

        Window("实时调试台", id: "effect") {
            DebugConsoleView()
                .environmentObject(model)
                .frame(minWidth: 1_160, minHeight: 760)
        }
        .defaultSize(width: 1_520, height: 940)
    }
}

@MainActor
final class PlayerModel: ObservableObject {
    @Published var title = "未加载音频"
    @Published var artist = "实时解析就绪"
    @Published var duration: TimeInterval = 0
    @Published var currentTime: TimeInterval = 0
    @Published var isPlaying = false
    @Published var fileURL: URL?
    @Published var errorMessage: String?
    @Published var displayZoomPercent = 100
    @Published var analysis = RealtimeAudioFeatures()
    @Published var analysisHistory: [RealtimeAudioFeatures] = []
    @Published var inputStatus = "等待音频"

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let analyzer = RealtimeAudioAnalyzer()
    private var audioFile: AVAudioFile?
    private var timer: Timer?
    private var playbackAnchor: TimeInterval = 0
    private var clockAnchor = CACurrentMediaTime()
    private var uiUpdatePending = false
    private var lastAnalysisDispatch = CACurrentMediaTime()

    var presentationTime: TimeInterval {
        guard isPlaying else { return currentTime }
        return min(duration, max(0, playbackAnchor + CACurrentMediaTime() - clockAnchor))
    }

    init() {
        analyzer.onFeatures = { [weak self] features in
            guard let self else { return }
            let now = CACurrentMediaTime()
            guard now - self.lastAnalysisDispatch >= (1.0 / 30.0) else { return }
            self.lastAnalysisDispatch = now
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.analysis = features
                self.analysisHistory.append(features)
                if self.analysisHistory.count > 240 { self.analysisHistory.removeFirst(self.analysisHistory.count - 240) }
            }
        }
        configureAudioGraph()
    }

    func startClock() {
        guard timer == nil else { return }
        let next = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentTime = self.presentationTime
                if self.duration > 0, self.currentTime >= self.duration - 0.02, self.isPlaying {
                    self.isPlaying = false
                    self.currentTime = self.duration
                }
            }
        }
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["mp3", "wav", "m4a", "aac", "aiff", "aif", "caf", "flac"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "打开音频"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url)
    }

    func load(_ url: URL) {
        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            playerNode.stop()
            audioFile = file
            fileURL = url
            title = url.deletingPathExtension().lastPathComponent
            artist = "\(url.pathExtension.uppercased()) · \(format.sampleRate.formatted(.number.precision(.fractionLength(0))) ) Hz · \(format.channelCount) ch"
            duration = Double(file.length) / format.sampleRate
            currentTime = 0
            playbackAnchor = 0
            isPlaying = false
            inputStatus = "已载入，等待播放"
            errorMessage = nil
            analysisHistory.removeAll()
            analysis = RealtimeAudioFeatures(sampleRate: format.sampleRate, channelCount: Int(format.channelCount))
            analyzer.reset(sampleRate: format.sampleRate, channelCount: Int(format.channelCount))
            if !engine.isRunning { try engine.start() }
        } catch {
            errorMessage = "无法打开音频：\(error.localizedDescription)"
            inputStatus = "载入失败"
        }
    }

    func togglePlayback() {
        guard audioFile != nil else { chooseFile(); return }
        if isPlaying {
            currentTime = presentationTime
            playerNode.pause()
            isPlaying = false
            inputStatus = "已暂停"
        } else {
            if currentTime >= duration { currentTime = 0 }
            scheduleFromCurrentTime()
            playerNode.play()
            anchorPlayback(at: currentTime)
            isPlaying = true
            inputStatus = "实时解析中"
        }
    }

    func seek(to time: TimeInterval) {
        guard audioFile != nil else { return }
        let clamped = min(max(0, time), duration)
        currentTime = clamped
        playbackAnchor = clamped
        clockAnchor = CACurrentMediaTime()
        if isPlaying {
            scheduleFromCurrentTime()
            playerNode.play()
        }
    }

    func skip(_ delta: TimeInterval) { seek(to: presentationTime + delta) }

    func scheduleFromCurrentTime() {
        guard let audioFile else { return }
        playerNode.stop()
        let sampleRate = audioFile.processingFormat.sampleRate
        let startFrame = AVAudioFramePosition(max(0, min(Double(audioFile.length - 1), currentTime * sampleRate)))
        let frames = AVAudioFrameCount(max(0, audioFile.length - startFrame))
        guard frames > 0 else { return }
        playerNode.scheduleSegment(audioFile, startingFrame: startFrame, frameCount: frames, at: nil) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.isPlaying else { return }
                self.isPlaying = false
                self.currentTime = self.duration
                self.inputStatus = "播放完成"
            }
        }
    }

    private func configureAudioGraph() {
        engine.attach(playerNode)
        let mixer = engine.mainMixerNode
        let format = mixer.outputFormat(forBus: 0)
        engine.connect(playerNode, to: mixer, format: format)
        let realtimeAnalyzer = analyzer
        let sampleRate = format.sampleRate
        mixer.installTap(onBus: 0, bufferSize: 512, format: format) { buffer, time in
            let timestamp = time.sampleTime >= 0 && sampleRate > 0 ? Double(time.sampleTime) / sampleRate : CACurrentMediaTime()
            realtimeAnalyzer.process(buffer: buffer, timestamp: timestamp)
        }
        do { try engine.start() } catch { inputStatus = "音频引擎启动失败" }
    }

    private func anchorPlayback(at time: TimeInterval) {
        playbackAnchor = time
        clockAnchor = CACurrentMediaTime()
    }
}

struct ControlPanelView: View {
    @EnvironmentObject private var model: PlayerModel
    @Environment(\.openWindow) private var openWindow
    private let accent = Color(red: 0.40, green: 0.86, blue: 0.75)

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    sourceSection
                    HStack(alignment: .top, spacing: 18) {
                        transportSection
                        liveSummarySection
                    }
                    analysisSection
                    HStack {
                        Text("实时链路：AVAudioEngine → PCM Tap → FFT / 分频 / 瞬态 / 节拍估计")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.42))
                        Spacer()
                        Button { openWindow(id: "effect") } label: {
                            Label("打开实时调试台", systemImage: "rectangle.split.3x3")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .background(accent, in: RoundedRectangle(cornerRadius: 7))
                                .foregroundStyle(Color.black.opacity(0.8))
                        }
                        .buttonStyle(.plain)
                        .disabled(model.fileURL == nil)
                        .opacity(model.fileURL == nil ? 0.45 : 1)
                    }
                }
                .padding(28)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { model.startClock() }
        .alert("播放错误", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("好", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 7) {
                Text("MOTION PLAYER / REALTIME AUDIO LAB")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(1.5)
                    .foregroundStyle(accent)
                Text("实时音频调试台")
                    .font(.system(size: 30, weight: .semibold))
                Text("控制播放、观察实时信号，并把音频分析结果映射到视觉效果。")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.46))
            }
            Spacer()
            StatusPill(text: model.inputStatus, color: model.isPlaying ? accent : .white.opacity(0.5), active: model.isPlaying)
        }
    }

    private var sourceSection: some View {
        DebugCard(title: "INPUT / 音频输入", subtitle: "文件只作为播放源；分析发生在播放时的 PCM tap") {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(accent.opacity(0.12))
                    .frame(width: 46, height: 46)
                    .overlay(Image(systemName: "waveform.path.ecg").foregroundStyle(accent))
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.fileURL?.lastPathComponent ?? "未选择音频")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Text(model.fileURL == nil ? "支持 MP3 / WAV / M4A / AAC / AIFF / CAF / FLAC" : model.artist)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                }
                Spacer()
                Button(action: model.chooseFile) {
                    Label("打开文件", systemImage: "folder")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 13).padding(.vertical, 9)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .keyboardShortcut("o", modifiers: .command)
            }
        }
    }

    private var transportSection: some View {
        DebugCard(title: "TRANSPORT / 播放控制", subtitle: "实时解析在播放引擎 tap 上持续运行") {
            VStack(spacing: 15) {
                HStack(spacing: 10) {
                    Button { model.skip(-10) } label: { Image(systemName: "gobackward.10") }.transportButton()
                    Button(action: model.togglePlayback) {
                        Label(model.isPlaying ? "暂停" : "播放", systemImage: model.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(accent, in: RoundedRectangle(cornerRadius: 7))
                            .foregroundStyle(Color.black.opacity(0.8))
                    }.buttonStyle(.plain).keyboardShortcut(.space, modifiers: [])
                    Button { model.skip(10) } label: { Image(systemName: "goforward.10") }.transportButton()
                    Spacer()
                    Text("\(formatTime(model.presentationTime)) / \(formatTime(model.duration))")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(accent)
                }
                Slider(value: Binding(get: { model.presentationTime }, set: { model.seek(to: $0) }), in: 0...max(0.01, model.duration))
                    .tint(accent)
                    .disabled(model.fileURL == nil)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var liveSummarySection: some View {
        DebugCard(title: "LIVE SUMMARY / 当前快照", subtitle: "约 30 Hz UI 更新；音频线程独立采集") {
            HStack(spacing: 22) {
                MetricValue(label: "RMS", value: db(model.analysis.rmsDB), color: accent)
                MetricValue(label: "PEAK", value: db(model.analysis.peakDB), color: Color.orange)
                MetricValue(label: "BASS", value: percent(model.analysis.bands[safe: 1] ?? 0), color: Color.orange)
                MetricValue(label: "BPM", value: model.analysis.bpm > 0 ? String(format: "%.0f", model.analysis.bpm) : "—", color: Color.blue)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var analysisSection: some View {
        DebugCard(title: "ANALYSIS CONFIG / 分析配置", subtitle: "固定低延迟参数，便于对比视觉响应") {
            HStack(spacing: 24) {
                ConfigLine(label: "FFT", value: "2048")
                ConfigLine(label: "HOP", value: "512 samples")
                ConfigLine(label: "WINDOW", value: "Hann")
                ConfigLine(label: "BANDS", value: "8 log bands")
                ConfigLine(label: "HISTORY", value: "240 frames")
                Spacer()
                Text("缩放")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
                Slider(value: Binding(get: { Double(model.displayZoomPercent) }, set: { model.displayZoomPercent = Int($0.rounded()) }), in: 50...250, step: 10)
                    .frame(width: 130)
                    .tint(accent)
                Text("\(model.displayZoomPercent)%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(accent)
            }
        }
    }

    private func formatTime(_ time: TimeInterval) -> String { String(format: "%02d:%02d.%01d", Int(time) / 60, Int(time) % 60, Int(time * 10) % 10) }
    private func db(_ value: Double) -> String { String(format: "%.1f dB", value) }
    private func percent(_ value: Double) -> String { String(format: "%.0f%%", value * 100) }
}

struct DebugConsoleView: View {
    @EnvironmentObject private var model: PlayerModel
    private let accent = Color(red: 0.40, green: 0.86, blue: 0.75)

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: 12) {
                consoleHeader
                HStack(spacing: 12) {
                    SignalScope(title: "TIME DOMAIN / 波形", subtitle: "最近 2.4 s · mono envelope", accent: accent, values: model.analysis.waveform, kind: .waveform)
                        .frame(minWidth: 390, maxWidth: .infinity)
                    SpectrumScope(title: "FREQUENCY DOMAIN / 频谱", subtitle: "25 Hz — 20 kHz · 对数频率", accent: accent, values: model.analysis.spectrum)
                        .frame(minWidth: 520, maxWidth: .infinity)
                    MeterColumn(analysis: model.analysis, accent: accent)
                        .frame(width: 218)
                }
                .frame(maxHeight: .infinity)
                HStack(spacing: 12) {
                    HistoryPanel(title: "ENERGY HISTORY / 能量趋势", accent: accent, values: model.analysisHistory.map(\.energyFast), secondary: model.analysisHistory.map(\.energySlow), labels: ["fast", "slow"])
                    HistoryPanel(title: "EVENT HISTORY / 瞬态与脉冲", accent: Color.orange, values: model.analysisHistory.map(\.punch), secondary: model.analysisHistory.map(\.spectralFlux), labels: ["punch", "flux"])
                    HistoryPanel(title: "STEREO FIELD / 立体声场", accent: Color.blue, values: model.analysisHistory.map(\.stereoWidth), secondary: model.analysisHistory.map { abs($0.balance) }, labels: ["width", "balance"])
                }
                .frame(height: 150)
                diagnosticsBar
            }
            .padding(16)
        }
        .preferredColorScheme(.dark)
    }

    private var consoleHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("REALTIME DEBUG CONSOLE")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundStyle(accent)
                Text(model.title)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
            }
            Spacer()
            Text(model.isPlaying ? "LIVE" : "IDLE")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(model.isPlaying ? accent : .white.opacity(0.4))
            Button(action: model.togglePlayback) {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 30, height: 26)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
        }
    }

    private var diagnosticsBar: some View {
        HStack(spacing: 0) {
            DiagnosticItem(label: "RMS", value: db(model.analysis.rmsDB))
            DiagnosticItem(label: "PEAK", value: db(model.analysis.peakDB))
            DiagnosticItem(label: "CENTROID", value: hz(model.analysis.spectralCentroid))
            DiagnosticItem(label: "FLUX", value: percent(model.analysis.spectralFlux))
            DiagnosticItem(label: "FLATNESS", value: percent(model.analysis.spectralFlatness))
            DiagnosticItem(label: "BANDWIDTH", value: hz(model.analysis.spectralBandwidth))
            DiagnosticItem(label: "DOMINANT", value: hz(model.analysis.dominantFrequency))
            DiagnosticItem(label: "CREST", value: String(format: "%.2f", model.analysis.crestFactor))
            DiagnosticItem(label: "LATENCY", value: String(format: "%.1f ms", model.analysis.latencyMilliseconds))
            Spacer()
            Text(model.analysis.silence ? "SILENCE GATE" : "SIGNAL ACTIVE")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(model.analysis.silence ? .white.opacity(0.35) : accent)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }

    private func db(_ value: Double) -> String { String(format: "%.1f dB", value) }
    private func hz(_ value: Double) -> String { value >= 1000 ? String(format: "%.1f kHz", value / 1000) : String(format: "%.0f Hz", value) }
    private func percent(_ value: Double) -> String { String(format: "%.0f%%", value * 100) }
}

struct MeterColumn: View {
    let analysis: RealtimeAudioFeatures
    let accent: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelTitle(title: "BANDS / 分频电平", subtitle: "实时能量 · 20 Hz — 20 kHz")
            ForEach(Array(zip(["SUB", "BASS", "UPPER", "LOW MID", "MID", "HIGH MID", "HIGH", "AIR"], analysis.bands.indices)), id: \.1) { item in
                HStack(spacing: 7) {
                    Text(item.0).font(.system(size: 8, design: .monospaced)).foregroundStyle(.white.opacity(0.48)).frame(width: 48, alignment: .leading)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.06))
                            Capsule().fill(meterColor(item.1)).frame(width: proxy.size.width * CGFloat(min(1, analysis.bands[item.1])))
                        }
                    }.frame(height: 7)
                    Text(String(format: "%3.0f", analysis.bands[item.1] * 100)).font(.system(size: 8, design: .monospaced)).foregroundStyle(.white.opacity(0.45)).frame(width: 24, alignment: .trailing)
                }.frame(height: 12)
            }
            Divider().overlay(.white.opacity(0.08))
            PanelTitle(title: "RHYTHM / 节奏", subtitle: "当前估计")
            SmallMetric(label: "BPM", value: analysis.bpm > 0 ? String(format: "%.0f", analysis.bpm) : "—", color: accent)
            SmallMetric(label: "BEAT PHASE", value: String(format: "%.2f", analysis.beatPhase), color: accent)
            SmallMetric(label: "CONFIDENCE", value: String(format: "%.0f%%", analysis.beatConfidence * 100), color: accent)
            SmallMetric(label: "PULSE", value: String(format: "%.0f%%", analysis.beatPulse * 100), color: Color.orange)
            Divider().overlay(.white.opacity(0.08))
            PanelTitle(title: "SPATIAL / 声场", subtitle: "L / R 与 Mid / Side")
            SmallMetric(label: "WIDTH", value: String(format: "%.0f%%", analysis.stereoWidth * 100), color: Color.blue)
            SmallMetric(label: "BALANCE", value: String(format: "%+.2f", analysis.balance), color: Color.blue)
            SmallMetric(label: "CORRELATION", value: String(format: "%+.2f", analysis.correlation), color: Color.blue)
            Spacer()
        }
        .padding(13)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
    private func meterColor(_ index: Int) -> Color { index < 3 ? .orange : index < 6 ? .yellow : .blue }
}

struct SignalScope: View {
    enum Kind { case waveform }
    let title: String; let subtitle: String; let accent: Color; let values: [Double]; let kind: Kind
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelTitle(title: title, subtitle: subtitle)
            GeometryReader { proxy in
                Canvas { context, size in
                    drawGrid(context: context, size: size)
                    guard values.count > 1 else { return }
                    var path = Path()
                    for index in values.indices {
                        let x = CGFloat(index) / CGFloat(max(1, values.count - 1)) * size.width
                        let value = min(1, values[index] * 8)
                        let y = size.height / 2 - CGFloat(value) * size.height * 0.45
                        if index == values.startIndex { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                    }
                    context.stroke(path, with: .color(accent), lineWidth: 1.4)
                    var lower = Path()
                    for index in values.indices.reversed() {
                        let x = CGFloat(index) / CGFloat(max(1, values.count - 1)) * size.width
                        let value = min(1, values[index] * 8)
                        let y = size.height / 2 + CGFloat(value) * size.height * 0.45
                        if index == values.indices.last { lower.move(to: CGPoint(x: x, y: y)) } else { lower.addLine(to: CGPoint(x: x, y: y)) }
                    }
                    context.stroke(lower, with: .color(accent.opacity(0.45)), lineWidth: 1)
                    context.stroke(Path(CGRect(x: 0, y: size.height / 2, width: size.width, height: 0)), with: .color(.white.opacity(0.15)), lineWidth: 1)
                }
            }
        }
        .padding(13)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
}

struct SpectrumScope: View {
    let title: String; let subtitle: String; let accent: Color; let values: [Double]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelTitle(title: title, subtitle: subtitle)
            GeometryReader { proxy in
                Canvas { context, size in
                    for i in 0...4 {
                        let y = CGFloat(i) / 4 * size.height
                        context.stroke(Path(CGRect(x: 0, y: y, width: size.width, height: 0)), with: .color(.white.opacity(i == 4 ? 0.14 : 0.07)), lineWidth: 1)
                    }
                    guard values.count > 1 else { return }
                    let width = size.width / CGFloat(values.count)
                    for index in values.indices {
                        let value = min(1, values[index])
                        let height = CGFloat(value) * size.height * 0.94
                        let rect = CGRect(x: CGFloat(index) * width, y: size.height - height, width: max(1, width - 1), height: height)
                        context.fill(Path(rect), with: .color(spectrumColor(at: CGFloat(index) / CGFloat(values.count))))
                    }
                }
            }
            HStack { Text("25 Hz"); Spacer(); Text("250 Hz"); Spacer(); Text("2 kHz"); Spacer(); Text("20 kHz") }
                .font(.system(size: 9, design: .monospaced)).foregroundStyle(.white.opacity(0.35))
        }
        .padding(13)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
    private func spectrumColor(at value: CGFloat) -> Color { Color(hue: 0.55 - Double(value) * 0.30, saturation: 0.72, brightness: 0.75 + Double(value) * 0.25) }
}

struct HistoryPanel: View {
    let title: String; let accent: Color; let values: [Double]; let secondary: [Double]; let labels: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text(title).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(.white.opacity(0.7)); Spacer(); Text(labels.joined(separator: " / ")).font(.system(size: 9, design: .monospaced)).foregroundStyle(.white.opacity(0.3)) }
            GeometryReader { proxy in
                Canvas { context, size in
                    drawGrid(context: context, size: size)
                    drawLine(values, context: &context, size: size, color: accent)
                    drawLine(secondary, context: &context, size: size, color: accent.opacity(0.38))
                }
            }
        }
        .padding(11)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
    private func drawLine(_ values: [Double], context: inout GraphicsContext, size: CGSize, color: Color) {
        guard values.count > 1 else { return }
        var path = Path()
        for index in values.indices {
            let x = CGFloat(index) / CGFloat(max(1, values.count - 1)) * size.width
            let y = size.height - CGFloat(min(1, max(0, values[index]))) * size.height
            if index == values.startIndex { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        context.stroke(path, with: .color(color), lineWidth: 1.2)
    }
}

struct DebugCard<Content: View>: View {
    let title: String; let subtitle: String; @ViewBuilder let content: () -> Content
    var body: some View { VStack(alignment: .leading, spacing: 13) { PanelTitle(title: title, subtitle: subtitle); content() }.padding(16).background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.08), lineWidth: 1)) }
}

struct PanelTitle: View { let title: String; let subtitle: String; var body: some View { VStack(alignment: .leading, spacing: 3) { Text(title).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(.white.opacity(0.76)); Text(subtitle).font(.system(size: 10, design: .monospaced)).foregroundStyle(.white.opacity(0.34)) } } }
struct StatusPill: View { let text: String; let color: Color; let active: Bool; var body: some View { HStack(spacing: 6) { Circle().fill(color).frame(width: 7, height: 7); Text(text.uppercased()).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(color) }.padding(.horizontal, 10).padding(.vertical, 7).background(color.opacity(0.09), in: Capsule()) } }
struct MetricValue: View { let label: String; let value: String; let color: Color; var body: some View { VStack(alignment: .leading, spacing: 5) { Text(label).font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(.white.opacity(0.4)); Text(value).font(.system(size: 17, weight: .semibold, design: .monospaced)).foregroundStyle(color) } } }
struct ConfigLine: View { let label: String; let value: String; var body: some View { VStack(alignment: .leading, spacing: 4) { Text(label).font(.system(size: 9, design: .monospaced)).foregroundStyle(.white.opacity(0.35)); Text(value).font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.72)) } } }
struct SmallMetric: View { let label: String; let value: String; let color: Color; var body: some View { HStack { Text(label).font(.system(size: 9, design: .monospaced)).foregroundStyle(.white.opacity(0.38)); Spacer(); Text(value).font(.system(size: 10, design: .monospaced)).foregroundStyle(color) } } }
struct DiagnosticItem: View { let label: String; let value: String; var body: some View { VStack(alignment: .leading, spacing: 3) { Text(label).font(.system(size: 8, design: .monospaced)).foregroundStyle(.white.opacity(0.32)); Text(value).font(.system(size: 10, design: .monospaced)).foregroundStyle(.white.opacity(0.72)) }.padding(.horizontal, 9) } }

private func drawGrid(context: GraphicsContext, size: CGSize) {
    for i in 1..<5 {
        let y = size.height * CGFloat(i) / 5
        context.stroke(Path(CGRect(x: 0, y: y, width: size.width, height: 0)), with: .color(.white.opacity(0.06)), lineWidth: 1)
    }
    for i in 1..<8 {
        let x = size.width * CGFloat(i) / 8
        context.stroke(Path(CGRect(x: x, y: 0, width: 0, height: size.height)), with: .color(.white.opacity(0.045)), lineWidth: 1)
    }
}

private struct AppBackground: View { var body: some View { Color(red: 0.035, green: 0.045, blue: 0.055).ignoresSafeArea() } }
private func formatTime(_ time: TimeInterval) -> String { String(format: "%02d:%02d.%01d", Int(time) / 60, Int(time) % 60, Int(time * 10) % 10) }
private func db(_ value: Double) -> String { String(format: "%.1f dB", value) }
private func percent(_ value: Double) -> String { String(format: "%.0f%%", value * 100) }
private extension View { func transportButton() -> some View { font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.66)).frame(width: 34, height: 34).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7)).buttonStyle(.plain) } }
private extension Collection { subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil } }
