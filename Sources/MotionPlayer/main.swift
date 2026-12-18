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
    @Published private(set) var isSystem = false
    @Published private(set) var captureSeconds: Double = 0
    private var systemSource: SystemSource?
    private var fileTimer: DispatchSourceTimer?
    private var generation = UUID()
    private var capturingSince: TimeInterval = 0
    private var hasFileTap = false
    var sourceTitle: String { isSystem ? "系统音频" : title }
    var canMonitor: Bool { isSystem || fileURL != nil }
    var actionText: String { isSystem ? (isPlaying ? "停止采集" : "开始采集") : (isPlaying ? "暂停" : "播放") }
    var actionIcon: String { isSystem ? (isPlaying ? "stop.fill" : "waveform") : (isPlaying ? "pause.fill" : "play.fill") }
    private var audioFile: AVAudioFile?
    private var timer: Timer?
    private var playbackAnchor: TimeInterval = 0
    private var clockAnchor = CACurrentMediaTime()
    private var lastAnalysisDispatch = CACurrentMediaTime()

    var presentationTime: TimeInterval {
        guard isPlaying, !isSystem else { return currentTime }
        return min(duration, max(0, playbackAnchor + CACurrentMediaTime() - clockAnchor))
    }

    init() { engine.attach(playerNode) }

    private func receiver() -> @Sendable (RealtimeAudioFeatures) -> Void {
        let token = generation
        return { @Sendable [weak self] features in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.isPlaying else { return }
                let now = CACurrentMediaTime()
                guard now - self.lastAnalysisDispatch >= 1.0 / 30.0 else { return }
                self.lastAnalysisDispatch = now
                self.analysis = features
                self.analysisHistory.append(features)
                if self.analysisHistory.count > 240 { self.analysisHistory.removeFirst(self.analysisHistory.count - 240) }
                if self.isSystem {
                    let status = features.silence ? "等待系统声音" : "正在采集系统音频"
                    if self.inputStatus != status { self.inputStatus = status }
                }
            }
        }
    }

    private func halt() {
        generation = UUID()
        if !isSystem, isPlaying { currentTime = presentationTime }
        isPlaying = false
        systemSource?.stop()
        systemSource = nil
        if hasFileTap {
            playerNode.stop()
            engine.mainMixerNode.removeTap(onBus: 0)
            hasFileTap = false
            engine.stop()
            engine.disconnectNodeOutput(playerNode)
        }
        fileTimer?.cancel()
        fileTimer = nil
    }

    private func clearSignal() {
        analysisHistory.removeAll(keepingCapacity: true)
        analysis = RealtimeAudioFeatures()
        lastAnalysisDispatch = 0
        captureSeconds = 0
    }

    func selectInput(system: Bool) {
        guard isSystem != system else { return }
        halt()
        clearSignal()
        isSystem = system
        if system { startSystem() }
        else { inputStatus = audioFile == nil ? "等待音频" : "已暂停" }
    }

    func stopSystem() {
        guard isSystem else { return }
        halt()
        inputStatus = "采集已停止"
    }

    private func startSystem() {
        guard #available(macOS 14.2, *) else {
            inputStatus = "系统版本不支持"
            errorMessage = "系统音频采集需要 macOS 14.2 或更高版本。"
            return
        }
        clearSignal()
        inputStatus = "正在连接系统音频"
        let source = OutputTap()
        systemSource = source
        do {
            let rate = try source.start(publish: receiver())
            analysis = RealtimeAudioFeatures(sampleRate: rate, channelCount: 2)
            capturingSince = CACurrentMediaTime()
            isPlaying = true
            inputStatus = "等待系统声音"
        } catch {
            stopSystem()
            errorMessage = error.localizedDescription
        }
    }

    func startClock() {
        guard timer == nil else { return }
        let next = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                if self.isSystem { self.captureSeconds = CACurrentMediaTime() - self.capturingSince }
                else { self.currentTime = self.presentationTime }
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
            guard file.length > 0, format.sampleRate > 0 else { throw InputFailure("文件中没有可播放的音频。") }
            halt()
            clearSignal()
            isSystem = false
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
            analysis = RealtimeAudioFeatures(sampleRate: format.sampleRate, channelCount: Int(format.channelCount))
        } catch {
            errorMessage = "无法打开音频：\(error.localizedDescription)"
            inputStatus = "载入失败"
        }
    }

    func togglePlayback() {
        if isSystem {
            if isPlaying { stopSystem() } else { startSystem() }
            return
        }
        guard audioFile != nil else { chooseFile(); return }
        if isPlaying {
            halt()
            inputStatus = "已暂停"
        } else {
            if currentTime >= duration { currentTime = 0 }
            playFile()
        }
    }

    func seek(to time: TimeInterval) {
        guard !isSystem, audioFile != nil else { return }
        let resume = isPlaying
        currentTime = min(max(0, time), duration)
        anchorPlayback(at: currentTime)
        if resume {
            if currentTime >= duration { finishPlayback() }
            else { scheduleFromCurrentTime() }
        }
    }

    func skip(_ delta: TimeInterval) { seek(to: presentationTime + delta) }
    private var segment = UUID()

    private func finishPlayback() {
        halt()
        currentTime = duration
        inputStatus = "播放完成"
    }

    private func scheduleFromCurrentTime() {
        guard let file = audioFile else { return }
        segment = UUID()
        let token = segment, session = generation
        playerNode.stop()
        let start = min(file.length - 1, AVAudioFramePosition(currentTime * file.processingFormat.sampleRate))
        let count = AVAudioFrameCount(clamping: file.length - start)
        playerNode.scheduleSegment(file, startingFrame: start, frameCount: count, at: nil,
                                   completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, session == self.generation, token == self.segment, !self.isSystem else { return }
                self.finishPlayback()
            }
        }
        playerNode.play()
        anchorPlayback(at: currentTime)
    }

    private func playFile() {
        guard let audioFile else { return }
        let mixer = engine.mainMixerNode
        engine.connect(playerNode, to: mixer, format: audioFile.processingFormat)
        let format = mixer.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            errorMessage = "没有可用的声音输出设备。"
            engine.disconnectNodeOutput(playerNode)
            return
        }
        clearSignal()
        let worker = AudioWorker(rate: format.sampleRate, publish: receiver())
        let inbox = worker.inbox
        mixer.installTap(onBus: 0, bufferSize: 512, format: format) { @Sendable buffer, _ in
            inbox.push(buffer.audioBufferList)
        }
        hasFileTap = true
        fileTimer = worker.start()
        do {
            try engine.start()
            scheduleFromCurrentTime()
            isPlaying = true
            inputStatus = "实时解析中"
        } catch {
            halt()
            errorMessage = error.localizedDescription
        }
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
                    HStack(spacing: 18) {
                        transportSection
                        // The transport sets the row height. The summary fills its half
                        // without resizing the row as the live readings change.
                        Color.clear.overlay { liveSummarySection }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    analysisSection
                    HStack {
                        Text(model.isSystem ? "系统输出 → 实时分析  ·  仅在本机处理，不保存音频" : "实时链路：AVAudioEngine → PCM Tap → FFT / 分频 / 瞬态 / 节拍估计")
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
                        .disabled(!model.canMonitor)
                        .opacity(model.canMonitor ? 1 : 0.45)
                    }
                }
                .padding(28)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { model.startClock() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.stopSystem() }
        .alert("音频输入", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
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
        DebugCard(title: "INPUT / 音频输入", subtitle: model.isSystem ? "实时分析其他应用的声音，音量和播放由原应用控制" : "选择本地文件，或直接采集系统正在播放的声音") {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(accent.opacity(0.12))
                    .frame(width: 46, height: 46)
                    .overlay(Image(systemName: model.isSystem ? "speaker.wave.2.fill" : "waveform.path.ecg").foregroundStyle(accent))
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.isSystem ? "系统音频" : (model.fileURL?.lastPathComponent ?? "未选择音频"))
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Text(model.isSystem ? (model.isPlaying ? String(format: "%.0f Hz · 2 ch · 系统输出", model.analysis.sampleRate) : "点击开始采集以连接系统输出") : (model.fileURL == nil ? "支持 MP3 / WAV / M4A / AAC / AIFF / CAF / FLAC" : model.artist))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                }
                Spacer()
                Picker("音频输入", selection: Binding(get: { model.isSystem }, set: { model.selectInput(system: $0) })) {
                    Text("本地文件").tag(false)
                    Text("系统音频").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 192)
                if !model.isSystem {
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
    }

    private var transportSection: some View {
        DebugCard(title: model.isSystem ? "CAPTURE / 采集控制" : "TRANSPORT / 播放控制", subtitle: model.isSystem ? "停止采集不会暂停其他应用的播放" : "实时解析在播放引擎 tap 上持续运行") {
            if model.isSystem {
                VStack(alignment: .leading, spacing: 15) {
                    HStack {
                        Button(action: model.togglePlayback) {
                            Label(model.actionText, systemImage: model.actionIcon)
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 15).padding(.vertical, 10)
                                .background(accent, in: RoundedRectangle(cornerRadius: 7))
                                .foregroundStyle(Color.black.opacity(0.8))
                        }.buttonStyle(.plain).keyboardShortcut(.space, modifiers: [])
                        Spacer()
                        Text(formatTime(model.captureSeconds)).font(.system(size: 12, design: .monospaced)).foregroundStyle(accent)
                    }
                    Text(model.isPlaying && !model.analysis.silence ? "已接收系统声音 · 立体声" : "若没有信号，请检查「隐私与安全性」中的系统录音权限。")
                        .font(.system(size: 11)).foregroundStyle(.secondary).frame(height: 20)
                }
            } else {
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
        }
        .frame(maxWidth: .infinity)
    }

    private var liveSummarySection: some View {
        DebugCard(title: "LIVE SUMMARY / 当前快照", subtitle: "约 30 Hz UI 更新；音频线程独立采集") {
            HStack(spacing: 0) {
                MetricValue(label: "RMS", value: db(model.analysis.rmsDB), color: accent)
                Spacer(minLength: 12)
                MetricValue(label: "PEAK", value: db(model.analysis.peakDB), color: Color.orange)
                Spacer(minLength: 12)
                MetricValue(label: "BASS", value: percent(model.analysis.bands[safe: 1] ?? 0), color: Color.orange)
                Spacer(minLength: 12)
                MetricValue(label: "BPM", value: model.analysis.bpm > 0 ? String(format: "%.0f", model.analysis.bpm) : "—", color: Color.blue)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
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
                Text(model.sourceTitle)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
            }
            Spacer()
            Text(model.isSystem ? model.inputStatus : (model.isPlaying ? "LIVE" : "IDLE"))
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(model.isPlaying ? accent : .white.opacity(0.4))
            Button(action: model.togglePlayback) {
                Image(systemName: model.actionIcon).accessibilityLabel(model.actionText)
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
