import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import QuartzCore

@main
@MainActor
enum MotionPlayerApp {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = PlayerModel()
    private var panel: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 只保留不可交互的应用名称，不创建子菜单或自动命令。
        let menu = NSMenu()
        menu.autoenablesItems = false
        let name = menu.addItem(withTitle: "MotionPlayer", action: nil, keyEquivalent: "")
        name.isEnabled = false
        NSApp.mainMenu = menu

        let window = ControlPanelWindow(model: model)
        panel = window
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel?.makeKeyAndOrderFront(nil)
        return true
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.terminate(nil)
    }
}

// 没有“窗口”菜单，两个窗口分别处理自己的快捷键，避免关闭调试台时退出应用。
private class PlayerWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard isKeyWindow, attachedSheet == nil, modifiers == .command else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "w": if !event.isARepeat { performClose(nil) }
        case "m": if !event.isARepeat { performMiniaturize(nil) }
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

// 控制面板自建标题栏，只创建关闭和最小化按钮，不给禁用的缩放按钮留位置。
private final class ControlPanelWindow: PlayerWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(model: PlayerModel) {
        let size = NSSize(width: 800, height: 600)
        let frame = NSRect(x: 0, y: 0, width: size.width, height: size.height + 32)
        // 自绘标题栏的按钮样式不会给窗口本身启用最小化。
        super.init(contentRect: frame, styleMask: [.borderless, .miniaturizable], backing: .buffered, defer: false)
        title = "MotionPlayer"
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
        collectionBehavior = [.fullScreenNone, .fullScreenDisallowsTiling]
        tabbingMode = .disallowed
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        minSize = frame.size
        maxSize = frame.size

        let root = NSView(frame: frame)
        root.wantsLayer = true
        root.layer?.cornerRadius = 16
        root.layer?.masksToBounds = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.16, alpha: 1).cgColor
        contentView = root
        let content = NSHostingView(rootView: ControlPanelView().environmentObject(model))
        content.sizingOptions = []
        content.frame = NSRect(origin: .zero, size: size)
        root.addSubview(content)

        let bar = PanelTitleBar(frame: NSRect(x: 0, y: size.height, width: size.width, height: 32))
        root.addSubview(bar)
        bar.installButtons(for: self)
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(x: 59, y: (bar.bounds.height - label.frame.height) / 2))
        bar.addSubview(label)
    }

    // 无边框窗口没有系统标题栏按钮，直接执行关闭与最小化。
    override func performClose(_ sender: Any?) { close() }
    override func performMiniaturize(_ sender: Any?) { miniaturize(sender) }
}

private final class PanelTitleBar: NSView {
    private let symbols = CAShapeLayer()

    func installButtons(for panel: ControlPanelWindow) {
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        guard let close = NSWindow.standardWindowButton(.closeButton, for: style),
              let minimize = NSWindow.standardWindowButton(.miniaturizeButton, for: style) else { return }
        close.action = #selector(NSWindow.performClose(_:))
        minimize.action = #selector(NSWindow.miniaturize(_:))
        for (button, x) in [(close, CGFloat(10)), (minimize, CGFloat(33))] {
            button.target = panel
            button.setFrameOrigin(NSPoint(x: x, y: bounds.midY - button.frame.height / 2))
            addSubview(button)
        }

        // 自建标题栏共享一个悬浮区。图层不拦截点击，两按钮之间移动时符号也不会闪烁。
        let group = close.frame.union(minimize.frame)
        addTrackingArea(NSTrackingArea(rect: group, options: [.mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: nil))
        wantsLayer = true
        symbols.frame = bounds
        symbols.path = Self.symbolPath(close: close.frame, minimize: minimize.frame)
        symbols.lineWidth = 1.5
        symbols.lineCap = .round
        symbols.fillColor = nil
        symbols.strokeColor = CGColor(gray: 0, alpha: 0.68)
        symbols.zPosition = 1
        symbols.isHidden = true
        symbols.actions = ["hidden": NSNull()]
        layer?.addSublayer(symbols)
    }

    static func symbolPath(close: CGRect, minimize: CGRect) -> CGPath {
        let path = CGMutablePath()
        for offset: CGFloat in [-2.5, 2.5] {
            path.move(to: CGPoint(x: close.midX - 2.5, y: close.midY - offset))
            path.addLine(to: CGPoint(x: close.midX + 2.5, y: close.midY + offset))
        }
        path.move(to: CGPoint(x: minimize.midX - 3.5, y: minimize.midY))
        path.addLine(to: CGPoint(x: minimize.midX + 3.5, y: minimize.midY))
        return path
    }

    override func mouseEntered(with event: NSEvent) { symbols.isHidden = false }
    override func mouseExited(with event: NSEvent) { symbols.isHidden = true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

private final class LatestFeatureInbox: @unchecked Sendable {
    struct Item: Sendable {
        let token: UUID
        let features: RealtimeAudioFeatures
    }

    private let lock = NSLock()
    private var item: Item?

    func store(_ features: RealtimeAudioFeatures, token: UUID) {
        lock.lock()
        defer { lock.unlock() }

        var next = features
        if let previous = item, previous.token == token {
            next.punch = max(next.punch, previous.features.punch)
            next.spectralFlux = max(next.spectralFlux, previous.features.spectralFlux)
            next.energyFast = max(next.energyFast, previous.features.energyFast)
            next.beatPulse = max(next.beatPulse, previous.features.beatPulse)
        }
        item = Item(token: token, features: next)
    }

    func take() -> Item? {
        lock.lock()
        defer { lock.unlock() }
        let result = item
        item = nil
        return result
    }

    func clear() {
        lock.lock()
        item = nil
        lock.unlock()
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
    private var fileConnected = false
    var canMonitor: Bool { isSystem || fileURL != nil }
    var actionText: String { isSystem ? (isPlaying ? "停止采集" : "开始采集") : (isPlaying ? "暂停" : "播放") }
    var actionIcon: String { isSystem ? (isPlaying ? "stop.fill" : "waveform") : (isPlaying ? "pause.fill" : "play.fill") }
    private var audioFile: AVAudioFile?
    private var timer: Timer?
    private var playbackAnchor: TimeInterval = 0
    private var clockAnchor = CACurrentMediaTime()
    private var pendingFeatures = LatestFeatureInbox()
    private var debugWindowController: DebugConsoleWindowController?

    var presentationTime: TimeInterval {
        guard isPlaying, !isSystem else { return currentTime }
        return min(duration, max(0, playbackAnchor + CACurrentMediaTime() - clockAnchor))
    }

    init() { engine.attach(playerNode) }

    func openDebugConsole() {
        if let debugWindowController {
            debugWindowController.present()
            return
        }
        let controller = DebugConsoleWindowController(model: self)
        debugWindowController = controller
        controller.present()
    }

    private func receiver() -> @Sendable (RealtimeAudioFeatures) -> Void {
        let token = generation
        let inbox = pendingFeatures
        return { @Sendable features in
            // 音频线程只覆盖“最新一帧”，不为每个音频分析结果创建 MainActor Task。
            inbox.store(features, token: token)
        }
    }

    private func displayPendingAnalysis() {
        guard let item = pendingFeatures.take(), item.token == generation, isPlaying else { return }
        let features = item.features
        analysis = features
        analysisHistory.append(features)
        if analysisHistory.count > AnalysisConfig.historyFrames { analysisHistory.removeFirst() }
        if isSystem {
            let status = features.silence ? "等待系统声音" : "正在采集系统音频"
            if inputStatus != status { inputStatus = status }
        }
    }

    private func halt() {
        pendingFeatures = LatestFeatureInbox()
        generation = UUID()
        if !isSystem, isPlaying { currentTime = presentationTime }
        isPlaying = false
        systemSource?.stop()
        systemSource = nil
        fileTimer?.cancel()
        fileTimer = nil
        if fileConnected {
            playerNode.stop()
            engine.stop()
            engine.disconnectNodeOutput(playerNode)
            fileConnected = false
        }
    }

    private func clearSignal() {
        analysisHistory.removeAll(keepingCapacity: true)
        analysis = RealtimeAudioFeatures()
        pendingFeatures.clear()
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
        let next = Timer(timeInterval: 1.0 / Double(AnalysisConfig.displayHz), repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                self.displayPendingAnalysis()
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
        fileTimer?.cancel()
        // 正在结束的旧任务只能写入旧收件箱，避免跳转后混入旧峰值。
        pendingFeatures = LatestFeatureInbox()
        clearSignal()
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
        let analysisClockAnchor = clockAnchor
        fileTimer = FileAnalysisClock.start(url: file.url, start: start, elapsed: {
            max(0, CACurrentMediaTime() - analysisClockAnchor)
        }, publish: receiver(), failure: { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self, session == self.generation, token == self.segment else { return }
                self.errorMessage = "本地音频分析失败：" + message
            }
        })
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
        fileConnected = true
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

@MainActor
private final class DebugConsoleWindowController: NSWindowController {
    init(model: PlayerModel) {
        let window = PlayerWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_520, height: 940),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)

        window.title = "实时音频调试台"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .visible
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 1_160, height: 760)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DebugConsoleView().environmentObject(model))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unsupported") }

    func present() {
        guard let window else { return }
        if !window.isVisible { window.center() }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct ControlPanelView: View {
    @EnvironmentObject private var model: PlayerModel
    private let accent = Color(red: 0.40, green: 0.86, blue: 0.75)

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    sourceSection
                    analysisSection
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
                Text("控制播放、观察实时信号，并把音频分析结果映射到视觉效果。")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.46))
            }
            Spacer()
            StatusPill(text: model.inputStatus, color: model.isPlaying ? accent : .white.opacity(0.5), active: model.isPlaying)
        }
    }

    private let inputHeight: CGFloat = 32

    private var inputSelector: some View {
        HStack(spacing: 0) {
            ForEach([false, true], id: \.self) { system in
                let selected = model.isSystem == system
                Button { model.selectInput(system: system) } label: {
                    Text(system ? "系统音频" : "本地文件")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: inputHeight)
                        .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .frame(width: 144, height: inputHeight)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("音频输入")
    }

    private var sourceSection: some View {
        DebugCard(title: model.isSystem ? "INPUT / 音频输入与采集" : "INPUT / 音频输入与播放",
                  subtitle: model.isSystem ? "采集其他应用的声音，停止采集不会暂停播放" : (model.fileURL == nil ? "支持 MP3 / WAV / M4A / AAC / AIFF / CAF / FLAC" : model.artist)) {
            HStack(spacing: 8) {
                inputSelector
                if model.isSystem {
                    playbackButton
                    Text(model.isPlaying ? String(format: "%.0f Hz · 2 ch · %@", model.analysis.sampleRate, model.inputStatus) : model.inputStatus)
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .help("若没有信号，请检查「隐私与安全性」中的系统录音权限。")
                    Spacer(minLength: 0)
                    Text(formatTime(model.captureSeconds))
                } else {
                    Button(action: model.chooseFile) {
                        HStack(spacing: 5) {
                            Image(systemName: "folder")
                            Text(model.fileURL?.lastPathComponent ?? "打开文件")
                                .truncationMode(.middle)
                        }
                        .font(.system(size: 12, weight: .medium))
                        .frame(minWidth: 70, maxWidth: 154, minHeight: inputHeight)
                        .padding(.horizontal, 7)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain).keyboardShortcut("o", modifiers: .command)
                    .help(model.fileURL?.path ?? "打开文件")
                    Button { model.skip(-10) } label: { Image(systemName: "gobackward.10") }
                        .transportButton().help("后退 10 秒")
                    playbackButton
                    Button { model.skip(10) } label: { Image(systemName: "goforward.10") }
                        .transportButton().help("前进 10 秒")
                    Slider(value: Binding(get: { model.presentationTime }, set: { model.seek(to: $0) }), in: 0...max(0.01, model.duration))
                        .tint(accent).frame(minWidth: 112, maxWidth: .infinity)
                        .disabled(model.fileURL == nil).accessibilityLabel("播放进度")
                    Text("\(formatTime(model.presentationTime)) / \(formatTime(model.duration))")
                        .fixedSize()
                }
            }
            .lineLimit(1).font(.system(size: 11, design: .monospaced))
        }
    }

    private var playbackButton: some View {
        Button(action: model.togglePlayback) {
            Label(model.actionText, systemImage: model.actionIcon)
                .font(.system(size: 12, weight: .semibold)).fixedSize()
                .padding(.horizontal, 10).frame(height: 34)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                .foregroundStyle(Color.white.opacity(0.85))
        }
        .buttonStyle(.plain).keyboardShortcut(.space, modifiers: [])
    }

    private var analysisSection: some View {
        DebugCard(title: "ANALYSIS CONFIG / 分析配置", subtitle: "固定低延迟参数，便于对比视觉响应") {
            HStack(spacing: 18) {
                ConfigLine(label: "FFT", value: "\(AnalysisConfig.fftSize)")
                ConfigLine(label: "HOP", value: "\(AnalysisConfig.hopSize) samples")
                ConfigLine(label: "WINDOW", value: "Hann")
                ConfigLine(label: "BANDS", value: "\(AnalysisConfig.bandsHz.count) bands")
                ConfigLine(label: "HISTORY", value: "\(AnalysisConfig.historyFrames) frames")
                Spacer(minLength: 0)
                Button { model.openDebugConsole() } label: {
                    Label("打开实时音频调试台", systemImage: "rectangle.split.3x3")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(accent, in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(Color.black.opacity(0.8))
                }
                .buttonStyle(.plain)
                .disabled(!model.canMonitor)
                .opacity(model.canMonitor ? 1 : 0.45)
                .fixedSize()
            }
            .lineLimit(1)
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
            HStack(spacing: 12) {
                charts
                MetricsPanel(analysis: model.analysis, accent: accent)
                    .frame(width: 260)
            }
            .padding(16)
        }
        .preferredColorScheme(.dark)
    }

    private var charts: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                SignalScope(title: "TIME DOMAIN / 波形", subtitle: "最近 20 ms · signed PCM", accent: accent, values: model.analysis.waveform)
                    .frame(minWidth: 0, maxWidth: .infinity)
                HistoryPanel(title: "ENERGY HISTORY / 能量趋势", accent: accent, values: model.analysisHistory.map(\.energyFast), secondary: model.analysisHistory.map(\.energySlow), labels: ["fast", "slow"])
                    .frame(minWidth: 0, maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 12) {
                HistoryPanel(title: "EVENT HISTORY / 瞬态与脉冲", accent: Color.orange, values: model.analysisHistory.map(\.punch), secondary: model.analysisHistory.map(\.beatPulse), labels: ["punch", "beat pulse"])
                    .frame(minWidth: 0, maxWidth: .infinity)
                HistoryPanel(title: "STEREO FIELD / 立体声场", accent: Color.blue, values: model.analysisHistory.map(\.stereoWidth), secondary: model.analysisHistory.map { abs($0.balance) }, labels: ["width", "balance"])
                    .frame(minWidth: 0, maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
            SpectrumScope(title: "FREQUENCY DOMAIN / 频谱", subtitle: "线性频率 · FFT 幅值 · 每 2 个频点取峰值", accent: accent, values: model.analysis.spectrum, sampleRate: model.analysis.sampleRate)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct MetricsPanel: View {
    let analysis: RealtimeAudioFeatures
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                PanelTitle(title: "BANDS / 分频电平", subtitle: "实时能量 · 20 Hz — 20 kHz")
                ForEach(Array(zip(["SUB", "BASS", "UPPER", "LOW MID", "MID", "HIGH MID", "HIGH", "AIR"], analysis.bands.indices)), id: \.1) { item in
                    HStack(spacing: 5) {
                        Text(item.0).font(.system(size: 8, design: .monospaced)).foregroundStyle(.white.opacity(0.48)).frame(width: 48, alignment: .leading)
                        Text(["20–60 Hz", "60–150 Hz", "150–250 Hz", "250–500 Hz", "500 Hz–2 kHz", "2–4 kHz", "4–8 kHz", "8–20 kHz"][item.1])
                            .font(.system(size: 7, design: .monospaced)).foregroundStyle(.white.opacity(0.36)).frame(width: 62, alignment: .leading)
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.06))
                                Capsule().fill(meterColor(item.1)).frame(width: proxy.size.width * CGFloat(min(1, analysis.bands[item.1])))
                            }
                        }.frame(height: 7)
                        Text(String(format: "%3.0f", analysis.bands[item.1] * 100)).font(.system(size: 8, design: .monospaced)).foregroundStyle(.white.opacity(0.45)).frame(width: 24, alignment: .trailing)
                    }.frame(height: 12)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                PanelTitle(title: "RHYTHM / 节奏", subtitle: "当前估计")
                SmallMetric(label: "BPM", value: analysis.bpm > 0 ? String(format: "%.0f", analysis.bpm) : "—", color: accent)
                SmallMetric(label: "BEAT PHASE", value: String(format: "%.2f", analysis.beatPhase), color: accent)
                SmallMetric(label: "CONFIDENCE", value: String(format: "%.0f%%", analysis.beatConfidence * 100), color: accent)
                SmallMetric(label: "PULSE", value: String(format: "%.0f%%", analysis.beatPulse * 100), color: Color.orange)
            }
            VStack(alignment: .leading, spacing: 6) {
                PanelTitle(title: "SPATIAL / 声场", subtitle: "L / R 与 Mid / Side")
                SmallMetric(label: "WIDTH", value: String(format: "%.0f%%", analysis.stereoWidth * 100), color: Color.blue)
                SmallMetric(label: "BALANCE", value: String(format: "%+.2f", analysis.balance), color: Color.blue)
                SmallMetric(label: "CORRELATION", value: String(format: "%+.2f", analysis.correlation), color: Color.blue)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("SIGNAL / 信号")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.76))
                    Spacer()
                    Text(analysis.silence ? "SILENCE GATE" : "SIGNAL ACTIVE")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(analysis.silence ? .white.opacity(0.35) : accent)
                }
                .padding(.bottom, 4)
                SmallMetric(label: "RMS", value: db(analysis.rmsDB), color: .white.opacity(0.8))
                SmallMetric(label: "PEAK", value: db(analysis.peakDB), color: .white.opacity(0.8))
                SmallMetric(label: "CENTROID", value: hz(analysis.spectralCentroid), color: .white.opacity(0.8))
                SmallMetric(label: "FLUX", value: percent(analysis.spectralFlux), color: .white.opacity(0.8))
                SmallMetric(label: "FLATNESS", value: percent(analysis.spectralFlatness), color: .white.opacity(0.8))
                SmallMetric(label: "BANDWIDTH", value: hz(analysis.spectralBandwidth), color: .white.opacity(0.8))
                SmallMetric(label: "DOMINANT", value: hz(analysis.dominantFrequency), color: .white.opacity(0.8))
                SmallMetric(label: "CREST", value: String(format: "%.2f", analysis.crestFactor), color: .white.opacity(0.8))
                SmallMetric(label: "LATENCY", value: String(format: "%.1f ms", analysis.latencyMilliseconds), color: .white.opacity(0.8))

            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }

    private func meterColor(_ index: Int) -> Color { index < 3 ? .orange : index < 6 ? .yellow : .blue }
    private func db(_ value: Double) -> String { String(format: "%.1f dB", value) }
    private func hz(_ value: Double) -> String { value >= 1000 ? String(format: "%.1f kHz", value / 1000) : String(format: "%.0f Hz", value) }
    private func percent(_ value: Double) -> String { String(format: "%.0f%%", value * 100) }
}

struct SignalScope: View {
    let title: String
    let subtitle: String
    let accent: Color
    let values: [Double]

    var body: some View {
        DebugCard(title: title, subtitle: subtitle) {
            Canvas { context, size in
                let axis = SignalAxis(size: size, kind: .waveform)
                axis.drawGrid(context: &context)
                let trace = signalTrace(values, width: axis.width, zeroY: axis.y(0), yPosition: axis.y)
                context.stroke(trace, with: .color(accent), style: StrokeStyle(lineWidth: 1.35, lineJoin: .round))
            }
        }
    }
}

struct SpectrumScope: View {
    let title: String
    let subtitle: String
    let accent: Color
    let values: [Double]
    let sampleRate: Double

    var body: some View {
        DebugCard(title: title, subtitle: subtitle) {
            Canvas { context, size in
                let limit = sampleRate > 0 ? min(20_000, sampleRate / 2) : 20_000
                let axis = SignalAxis(size: size, kind: .spectrum(limit))
                axis.drawGrid(context: &context)
                guard !values.isEmpty, axis.width > 0 else { return }
                // 每对相邻频点取峰值，末尾的单个频点独立成柱。
                let barCount = (values.count + 1) / 2
                let pitch = axis.width / CGFloat(barCount)
                let gap = min(1, pitch * 0.2)
                var bars = Path()
                for bar in 0..<barCount {
                    let first = bar * 2
                    let peak = max(values[first], values[min(first + 1, values.count - 1)])
                    let top = axis.y(peak)
                    guard top < axis.height else { continue }
                    bars.addRect(CGRect(x: CGFloat(bar) * pitch + gap / 2, y: top,
                                        width: pitch - gap, height: axis.height - top))
                }
                context.fill(bars, with: .color(accent.opacity(0.86)))
            }
        }
    }
}

struct HistoryPanel: View {
    let title: String
    let accent: Color
    let values: [Double]
    let secondary: [Double]
    let labels: [String]

    var body: some View {
        DebugCard(title: title, subtitle: labels.joined(separator: " / ")) {
            Canvas { context, size in
                let axis = SignalAxis(size: size, kind: .percentage)
                axis.drawGrid(context: &context)
                drawLine(values, context: &context, axis: axis, color: accent)
                drawLine(secondary, context: &context, axis: axis, color: accent.opacity(0.38))
            }
        }
    }

    private func drawLine(_ values: [Double], context: inout GraphicsContext, axis: SignalAxis, color: Color) {
        let trace = signalTrace(values, width: axis.width, zeroY: axis.y(0), yPosition: axis.y)
        context.stroke(trace, with: .color(color), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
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

private let signalGridColumns = 8

private struct SignalAxis {
    enum Kind { case waveform, percentage, spectrum(Double) }
    let size: CGSize
    let kind: Kind

    private let gutter: CGFloat = 40
    private let top: CGFloat = 7
    var width: CGFloat { max(0, size.width - gutter) }
    var height: CGFloat {
        let bottom: CGFloat = if case .spectrum = kind { 21 } else { 7 }
        return max(0, size.height - top - bottom)
    }

    func y(_ value: Double) -> CGFloat {
        let unit: Double
        switch kind {
        case .waveform: unit = (value + 1) / 2
        case .percentage, .spectrum: unit = value
        }
        return height * CGFloat(1 - min(1, max(0, unit)))
    }

    func drawGrid(context: inout GraphicsContext) {
        context.translateBy(x: gutter, y: top)
        var grid = Path()
        let divisions = height < 72 ? 2 : 4
        for i in 0...divisions {
            let fraction = Double(i) / Double(divisions)
            let value: Double
            let caption: String
            switch kind {
            case .waveform:
                value = 2 * fraction - 1
                caption = String(format: "%.2f", value)
            case .percentage:
                value = fraction
                caption = String(format: "%.0f%%", value * 100)
            case .spectrum:
                value = fraction
                caption = String(format: "%.2f", value)
            }
            let position = y(value)
            grid.move(to: CGPoint(x: -3, y: position))
            grid.addLine(to: CGPoint(x: width, y: position))
            context.draw(label(caption), at: CGPoint(x: -6, y: position), anchor: .trailing)
        }
        let columns: Int
        switch kind {
        case .spectrum: columns = 4
        case .waveform, .percentage: columns = signalGridColumns
        }
        for i in 0...columns {
            let x = width * CGFloat(i) / CGFloat(columns)
            grid.move(to: CGPoint(x: x, y: 0))
            grid.addLine(to: CGPoint(x: x, y: height))
            if case let .spectrum(limit) = kind {
                let text = i == 0 ? "0 Hz" : String(format: "%g kHz", limit * Double(i) / Double(columns) / 1000)
                let anchor: UnitPoint = i == 0 ? .leading : (i == columns ? .trailing : .center)
                context.draw(label(text), at: CGPoint(x: x, y: height + 13), anchor: anchor)
            }
        }
        context.stroke(grid, with: .color(.white.opacity(0.10)), lineWidth: 1)
    }

    private func label(_ text: String) -> Text {
        Text(verbatim: text).font(.system(size: 10, design: .monospaced)).foregroundColor(.white.opacity(0.62))
    }
}

private func signalTrace(_ values: [Double], width: CGFloat, zeroY: CGFloat, yPosition: (Double) -> CGFloat) -> Path {
    // 前七格绘制采样值，末端回零后沿同一路径走完第八格。
    let zeroX = width * CGFloat(signalGridColumns - 1) / CGFloat(signalGridColumns)
    var path = Path()
    if values.isEmpty {
        path.move(to: CGPoint(x: 0, y: zeroY))
    } else {
        let lastX = zeroX - min(2, zeroX / CGFloat(values.count))
        let step = lastX / CGFloat(max(1, values.count - 1))
        path.move(to: CGPoint(x: 0, y: yPosition(values[0])))
        for index in values.indices.dropFirst() {
            path.addLine(to: CGPoint(x: CGFloat(index) * step, y: yPosition(values[index])))
        }
        if values.count == 1 {
            path.addLine(to: CGPoint(x: lastX, y: yPosition(values[0])))
        }
        path.addLine(to: CGPoint(x: zeroX, y: zeroY))
    }
    path.addLine(to: CGPoint(x: width, y: zeroY))
    return path
}

private struct AppBackground: View { var body: some View { Color(red: 0.035, green: 0.045, blue: 0.055).ignoresSafeArea() } }
private func formatTime(_ time: TimeInterval) -> String { String(format: "%02d:%02d.%01d", Int(time) / 60, Int(time) % 60, Int(time * 10) % 10) }
private func db(_ value: Double) -> String { String(format: "%.1f dB", value) }
private func percent(_ value: Double) -> String { String(format: "%.0f%%", value * 100) }
private extension View { func transportButton() -> some View { font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.66)).frame(width: 34, height: 34).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7)).buttonStyle(.plain) } }
private extension Collection { subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil } }
