import CoreAudio
import AVFoundation
import Accelerate
import Foundation

enum AnalysisConfig {
    // FFT：每次用 2048 个采样点分析频谱。48 kHz 下覆盖 42.7 ms，频点间距约 23.4 Hz。
    static let fftSize = 2048
    // HOP：每前进 256 个采样点分析一次，48 kHz 下间隔约 5.3 ms，相邻窗口重叠 87.5%。
    static let hopSize = 256
    // BANDS：把 20 Hz 到 20 kHz 分成八段，按频率从低到高对应调试台的电平条。
    static let bandsHz: [(Double, Double)] = [(20, 60), (60, 150), (150, 250), (250, 500), (500, 2_000), (2_000, 4_000), (4_000, 8_000), (8_000, 20_000)]
    static let displayHz = 60
    // HISTORY：趋势图保存的是界面帧，按每秒 60 帧保留约 8 秒，而非 480 个 FFT 窗口。
    static let historyFrames = displayHz * 8
}

struct RealtimeAudioFeatures: Sendable {
    var timestamp: TimeInterval = 0
    var sampleRate: Double = 0
    var channelCount: Int = 0
    var bufferSize: Int = 0
    var fftSize: Int = AnalysisConfig.fftSize
    var latencyMilliseconds: Double = 0

    var peak: Double = 0
    var rms: Double = 0
    var peakDB: Double = -78
    var rmsDB: Double = -78
    var crestFactor: Double = 0
    var silence: Bool = true

    var spectrum: [Double] = []
    var bands: [Double] = Array(repeating: 0, count: 8)
    var bandDB: [Double] = Array(repeating: -78, count: 8)
    var bandHits: [Double] = Array(repeating: 0, count: 3)
    var waveform: [Double] = []

    var spectralCentroid: Double = 0
    var spectralFlux: Double = 0
    var spectralFlatness: Double = 0
    var spectralBandwidth: Double = 0
    var dominantFrequency: Double = 0

    var energyFast: Double = 0
    var energyMedium: Double = 0
    var energySlow: Double = 0
    var energyDelta: Double = 0
    var activity: Double = 0
    var punch: Double = 0

    var bpm: Double = 0
    var beatPhase: Double = 0
    var beatPulse: Double = 0
    var beatStrength: Double = 0
    var beatConfidence: Double = 0

    var leftRMS: Double = 0
    var rightRMS: Double = 0
    var stereoWidth: Double = 0
    var balance: Double = 0
    var correlation: Double = 1
}

final class RealtimeAudioAnalyzer {
    var onFeatures: (@Sendable (RealtimeAudioFeatures) -> Void)?

    private let fftSize: Int
    private let hopSize: Int
    private let analysisWindow: [Float]
    private var fftSetup: FFTSetup?
    private var sampleRate: Double = 48_000
    private var channelCount = 2
    private var sampleHistory: [Float]
    private var historyWriteIndex = 0
    private var historyCount = 0
    private var hopAccumulator = 0
    private var runningSeconds: TimeInterval = 0
    private var previousMagnitudes: [Float]
    private var previousEnergy: Double = 0
    private var fastEnergy: Double = 0
    private var mediumEnergy: Double = 0
    private var slowEnergy: Double = 0
    private var beatIntervals: [Double] = []
    private var lastOnsetTime: TimeInterval?
    private var lastBeatTime: TimeInterval?
    private var lastBeatPulseStrength: Double = 0
    private var lastFeatureTime: TimeInterval = 0

    init(fftSize: Int = AnalysisConfig.fftSize, hopSize: Int = AnalysisConfig.hopSize) {
        self.fftSize = fftSize
        self.hopSize = hopSize
        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        analysisWindow = window
        sampleHistory = Array(repeating: 0, count: fftSize)
        previousMagnitudes = Array(repeating: 0, count: fftSize / 2)
        fftSetup = vDSP_create_fftsetup(vDSP_Length(log2(Float(fftSize))), FFTRadix(kFFTRadix2))
    }

    deinit {
        if let fftSetup { vDSP_destroy_fftsetup(fftSetup) }
    }

    func reset(sampleRate: Double, channelCount: Int) {
        self.sampleRate = max(1, sampleRate)
        self.channelCount = max(1, channelCount)
        sampleHistory = Array(repeating: 0, count: fftSize)
        historyWriteIndex = 0
        historyCount = 0
        hopAccumulator = 0
        runningSeconds = 0
        previousMagnitudes = Array(repeating: 0, count: fftSize / 2)
        previousEnergy = 0
        fastEnergy = 0
        mediumEnergy = 0
        slowEnergy = 0
        beatIntervals.removeAll(keepingCapacity: true)
        lastOnsetTime = nil
        lastBeatTime = nil
        lastBeatPulseStrength = 0
        lastFeatureTime = 0
    }

    func process(buffer: AVAudioPCMBuffer, timestamp: TimeInterval) {
        guard let channels = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }
        let count = min(Int(buffer.format.channelCount), max(1, channelCount))
        var blockPeak: Float = 0
        var blockSquare: Double = 0
        var leftSquare: Double = 0
        var rightSquare: Double = 0
        var leftRightProduct: Double = 0

        for frame in 0..<frames {
            var mono: Float = 0
            for channel in 0..<count { mono += channels[channel][frame] }
            mono /= Float(count)
            let left = channels[0][frame]
            let right = count > 1 ? channels[1][frame] : left
            let leftValue = Double(left)
            let rightValue = Double(right)
            leftSquare += leftValue * leftValue
            rightSquare += rightValue * rightValue
            leftRightProduct += leftValue * rightValue
            blockPeak = max(blockPeak, abs(mono))
            blockSquare += Double(mono * mono)
            sampleHistory[historyWriteIndex] = mono
            historyWriteIndex = (historyWriteIndex + 1) % fftSize
            historyCount = min(fftSize, historyCount + 1)
            hopAccumulator += 1
        }

        runningSeconds = timestamp
        let blockRMS = sqrt(blockSquare / Double(frames))
        let leftRMS = sqrt(leftSquare / Double(frames))
        let rightRMS = sqrt(rightSquare / Double(frames))
        let side = abs(leftRMS - rightRMS) / max(0.000_1, leftRMS + rightRMS)
        let correlation = leftRightProduct / max(0.000_1, sqrt(leftSquare * rightSquare))
        let fastTarget = min(1, blockRMS * 3.0)
        fastEnergy += (fastTarget - fastEnergy) * (fastTarget > fastEnergy ? 0.55 : 0.18)
        mediumEnergy += (fastTarget - mediumEnergy) * (fastTarget > mediumEnergy ? 0.16 : 0.045)
        slowEnergy += (fastTarget - slowEnergy) * 0.018

        if hopAccumulator >= hopSize && historyCount >= fftSize {
            hopAccumulator = 0
            let features = analyzeWindow(
                timestamp: timestamp,
                peak: Double(blockPeak),
                rms: blockRMS,
                leftRMS: leftRMS,
                rightRMS: rightRMS,
                stereoWidth: side,
                correlation: correlation
            )
            onFeatures?(features)
        }
    }


    private func analyzeWindow(timestamp: TimeInterval, peak: Double, rms: Double, leftRMS: Double, rightRMS: Double, stereoWidth: Double, correlation: Double) -> RealtimeAudioFeatures {
        guard let fftSetup else { return RealtimeAudioFeatures() }
        var input = [Float](repeating: 0, count: fftSize)
        for index in 0..<fftSize {
            let sourceIndex = (historyWriteIndex + index) % fftSize
            input[index] = sampleHistory[sourceIndex]
        }
        // 显示频谱使用原始 PCM；瞬态检测使用独立的加窗频谱，避免相位泄漏造成误触发。
        let rawMagnitudes = fftMagnitudes(input, setup: fftSetup)
        var analysisInput = input
        vDSP_vmul(analysisInput, 1, analysisWindow, 1, &analysisInput, 1, vDSP_Length(fftSize))
        var magnitudes = fftMagnitudes(analysisInput, setup: fftSetup)

        let scale = 1.0 / Float(fftSize)
        for index in rawMagnitudes.indices { magnitudes[index] = sqrt(max(0, magnitudes[index])) * scale * 2 }
        var displayMagnitudes = rawMagnitudes
        for index in displayMagnitudes.indices { displayMagnitudes[index] = sqrt(max(0, displayMagnitudes[index])) * scale * 2 }
        let binHz = sampleRate / Double(fftSize)
        let frequencyLimit = min(20_000.0, sampleRate / 2)
        let maxBin = min(magnitudes.count - 1, max(1, Int(frequencyLimit / binHz)))
        let bandsHz = AnalysisConfig.bandsHz
        var bands = [Double](repeating: 0, count: bandsHz.count)
        for band in bandsHz.indices {
            let low = max(1, Int(bandsHz[band].0 / binHz))
            let high = min(maxBin, max(low, Int(bandsHz[band].1 / binHz)))
            if low <= high {
                var sum: Float = 0
                var peak: Float = 0
                for index in low...high {
                    let magnitude = magnitudes[index]
                    sum += magnitude
                    peak = max(peak, magnitude)
                }
                let width = Float(high - low + 1)
                let value = (sum / width) * 0.75 + peak * 0.25
                bands[band] = softClip(Double(value) * 8.0)
            }
        }

        var sum: Double = 0
        var weighted: Double = 0
        var logarithmicSum: Double = 0
        var arithmeticSum: Double = 0
        var flux: Double = 0
        var dominant = 0
        var dominantValue: Float = 0
        for index in 1...maxBin {
            let value = Double(magnitudes[index])
            let frequency = Double(index) * binHz
            sum += value
            weighted += value * frequency
            logarithmicSum += log(max(value, 0.000_000_1))
            arithmeticSum += value
            let delta = max(0, Double(magnitudes[index] - previousMagnitudes[index]))
            flux += delta
            if magnitudes[index] > dominantValue { dominantValue = magnitudes[index]; dominant = index }
            previousMagnitudes[index] = magnitudes[index]
        }
        let centroid = weighted / max(0.000_1, sum)
        let flatness = exp(logarithmicSum / Double(maxBin)) / max(0.000_1, arithmeticSum / Double(maxBin))
        var bandwidthSum: Double = 0
        for index in 1...maxBin {
            let frequency = Double(index) * binHz
            bandwidthSum += pow(frequency - centroid, 2) * Double(magnitudes[index])
        }
        let bandwidth = sqrt(bandwidthSum / max(0.000_1, sum))
        let normalizedFlux = min(1, flux * 5.0)
        let energy = min(1, rms * 3.0)
        let delta = max(0, energy - previousEnergy)
        previousEnergy = energy
        let onset = min(1, normalizedFlux * 1.8 + delta * 2.2)
        let hitBands = [bands[0] + bands[1], bands[3] + bands[4], bands[6] + bands[7]].map { min(1, max(0, $0)) }
        // punch 只在低频能量伴随变化时出现，持续低音本身不再被当成瞬态。
        let punch = min(1, onset * 0.82 + delta * 0.35 + hitBands[0] * onset * 0.22)

        let threshold = max(0.24, activityThreshold())
        let canTriggerBeat = lastOnsetTime.map { timestamp - $0 > 0.25 } ?? true
        let beatDetected = onset > threshold && canTriggerBeat
        var bpm = estimateBPM(timestamp: timestamp, beatDetected: beatDetected)
        if bpm < 1 { bpm = 0 }
        let phase: Double
        if bpm > 0, let lastBeatTime {
            let interval = 60 / bpm
            let elapsed = max(0, timestamp - lastBeatTime)
            phase = elapsed.truncatingRemainder(dividingBy: interval) / interval
        } else {
            phase = 0
        }
        let pulse: Double
        if beatDetected {
            lastBeatTime = timestamp
            lastBeatPulseStrength = min(1, onset + 0.35)
            pulse = lastBeatPulseStrength
        } else if let lastBeatTime {
            let lastBeatDistance = timestamp - lastBeatTime
            pulse = lastBeatDistance < 0.35 ? lastBeatPulseStrength * exp(-lastBeatDistance * 8) : 0
        } else {
            pulse = 0
        }

        fastEnergy = fastEnergy.isFinite ? fastEnergy : energy
        mediumEnergy = mediumEnergy.isFinite ? mediumEnergy : energy
        slowEnergy = slowEnergy.isFinite ? slowEnergy : energy
        let silence = rms < 0.002 && peak < 0.008
        let bandDB = bands.map { $0 > 0 ? max(-78, 20 * log10($0)) : -78 }
        let spectrum = makeRawSpectrum(magnitudes: displayMagnitudes, maxBin: maxBin)
        let waveform = makeWaveform()
        let peakDB = max(-78, 20 * log10(max(0.000_01, peak)))
        let rmsDB = max(-78, 20 * log10(max(0.000_01, rms)))
        let activity = min(1, normalizedFlux * 1.8 + min(1, onset * 0.6) + min(1, hitBands.reduce(0, +) / 3))
        // 音频帧时间与单调时钟采用不同时间基准，不能直接相减；此处报告分析窗口对应的确定性时长。
        let processingLatency = Double(fftSize + hopSize) / sampleRate * 1000
        lastFeatureTime = timestamp
        return RealtimeAudioFeatures(
            timestamp: timestamp,
            sampleRate: sampleRate,
            channelCount: channelCount,
            bufferSize: hopSize,
            fftSize: fftSize,
            latencyMilliseconds: processingLatency,
            peak: peak,
            rms: rms,
            peakDB: peakDB,
            rmsDB: rmsDB,
            crestFactor: rms > 0.000_01 ? peak / rms : 0,
            silence: silence,
            spectrum: spectrum,
            bands: bands,
            bandDB: bandDB,
            bandHits: hitBands,
            waveform: waveform,
            spectralCentroid: centroid,
            spectralFlux: normalizedFlux,
            spectralFlatness: min(1, flatness),
            spectralBandwidth: bandwidth,
            dominantFrequency: Double(dominant) * binHz,
            energyFast: fastEnergy,
            energyMedium: mediumEnergy,
            energySlow: slowEnergy,
            energyDelta: delta,
            activity: activity,
            punch: punch,
            bpm: bpm,
            beatPhase: phase,
            beatPulse: pulse,
            beatStrength: beatDetected ? min(1, onset + 0.2) : 0,
            beatConfidence: beatIntervals.count >= 3 ? min(1, Double(beatIntervals.count) / 8) : 0,
            leftRMS: leftRMS,
            rightRMS: rightRMS,
            stereoWidth: stereoWidth,
            balance: (rightRMS - leftRMS) / max(0.000_1, rightRMS + leftRMS),
            correlation: correlation
        )
    }

    private func fftMagnitudes(_ input: [Float], setup: FFTSetup) -> [Float] {
        var real = [Float](repeating: 0, count: fftSize / 2)
        var imaginary = [Float](repeating: 0, count: fftSize / 2)
        var magnitudes = [Float](repeating: 0, count: fftSize / 2)
        real.withUnsafeMutableBufferPointer { realBuffer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryBuffer in
                var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imaginaryBuffer.baseAddress!)
                input.withUnsafeBufferPointer { inputBuffer in
                    inputBuffer.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) { packed in
                        vDSP_ctoz(packed, 2, &split, 1, vDSP_Length(fftSize / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2(Float(fftSize))), FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(fftSize / 2))
            }
        }
        return magnitudes
    }

    private func makeRawSpectrum(magnitudes: [Float], maxBin: Int) -> [Double] {
        // 直接返回当前 FFT 帧的幅值 bin，不做分组、平滑、软压缩或视觉重映射。
        guard maxBin >= 1 else { return [] }
        return magnitudes[1...maxBin].map(Double.init)
    }

    private func makeWaveform() -> [Double] {
        // 示波器显示最近 20 ms 的原始 PCM，保留正负振幅，不再显示 RMS 包络。
        let windowSamples = max(1, Int((sampleRate * 0.020).rounded()))
        let sampleCount = min(historyCount, windowSamples)
        guard sampleCount > 1 else { return [] }

        var dcSum = 0.0
        let first = (historyWriteIndex - sampleCount + fftSize) % fftSize
        for offset in 0..<sampleCount {
            dcSum += Double(sampleHistory[(first + offset) % fftSize])
        }
        let dc = dcSum / Double(sampleCount)
        let pointCount = min(480, sampleCount)

        return (0..<pointCount).map { index in
            let position = pointCount == 1 ? 0 : Int(Double(index) * Double(sampleCount - 1) / Double(pointCount - 1))
            return Double(sampleHistory[(first + position) % fftSize]) - dc
        }
    }

    private func softClip(_ value: Double) -> Double {
        value / (1 + value)
    }

    private func activityThreshold() -> Double {
        min(0.72, max(0.20, 0.24 + slowEnergy * 0.35))
    }

    private func estimateBPM(timestamp: TimeInterval, beatDetected: Bool) -> Double {
        guard beatDetected else {
            return beatIntervals.isEmpty ? 0 : 60 / median(beatIntervals)
        }
        if let lastOnsetTime {
            let interval = timestamp - lastOnsetTime
            if interval > 0.25 && interval < 1.5 {
                beatIntervals.append(interval)
                if beatIntervals.count > 12 { beatIntervals.removeFirst() }
            }
        }
        self.lastOnsetTime = timestamp
        guard beatIntervals.count >= 2 else { return 0 }
        var bpm = 60 / median(beatIntervals)
        while bpm < 70 { bpm *= 2 }
        while bpm > 180 { bpm /= 2 }
        return bpm
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[sorted.count / 2]
    }
}

// MARK: - 实时 PCM 输入与系统音频采集

// 仅音频输入回调写入环形缓冲区。分析端短暂持锁复制完整数据块；若锁正被占用则丢弃该块，避免阻塞 Core Audio。
final class AudioInbox: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity = 16384
    private var left = [Float](repeating: 0, count: 16384)
    private var right = [Float](repeating: 0, count: 16384)
    private var head = 0, tail = 0, available = 0

    func push(_ list: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let first = buffers.first, let base = first.mData, first.mNumberChannels > 0 else { return }
        let stride = Int(first.mNumberChannels)
        let l = base.assumingMemoryBound(to: Float.self)
        let r: UnsafeMutablePointer<Float>
        var count = Int(first.mDataByteSize) / (4 * stride)
        if stride > 1 {
            r = l.advanced(by: 1)
        } else if buffers.count >= 2, let second = buffers[1].mData {
            r = second.assumingMemoryBound(to: Float.self)
            count = min(count, Int(buffers[1].mDataByteSize) / 4)
        } else { r = l }
        guard count > 0, lock.try() else { return }
        defer { lock.unlock() }
        for i in max(0, count - capacity)..<count {
            left[head] = l[i * stride]
            right[head] = r[i * stride]
            head = (head + 1) % capacity
        }
        available = min(capacity, available + count)
        tail = (head + capacity - available) % capacity
    }

    func pull(into buffer: AVAudioPCMBuffer) -> Bool {
        guard let data = buffer.floatChannelData else { return false }
        let size = Int(buffer.frameCapacity)
        lock.lock()
        defer { lock.unlock() }
        guard available >= size else { return false }
        for i in 0..<size {
            data[0][i] = left[tail]
            data[1][i] = right[tail]
            tail = (tail + 1) % capacity
        }
        buffer.frameLength = buffer.frameCapacity
        available -= size
        return true
    }
}

// 每个音频会话的可变数字信号处理状态只在其串行分析队列中访问。
final class AudioWorker: Sendable {
    let inbox = AudioInbox()
    private let queue = DispatchQueue(label: "MotionPlayer.analysis", qos: .userInitiated)
    private let rate: Double
    private let publish: @Sendable (RealtimeAudioFeatures) -> Void
    init(rate: Double, publish: @escaping @Sendable (RealtimeAudioFeatures) -> Void) {
        self.rate = rate
        self.publish = publish
    }

    func start() -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let rate = self.rate, inbox = self.inbox, publish = self.publish
        let analyzer = RealtimeAudioAnalyzer()
        analyzer.reset(sampleRate: rate, channelCount: 2)
        analyzer.onFeatures = publish
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let hop = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(AnalysisConfig.hopSize))!
        var frame: Int64 = 0
        timer.setEventHandler {
            // 每次只处理一个 hop，并按采样率定时，避免 tap 一次交付大块数据时把多个波形更新挤在同一轮里。
            guard inbox.pull(into: hop) else { return }
            frame += Int64(hop.frameLength)
            analyzer.process(buffer: hop, timestamp: Double(frame) / rate)
        }
        let hopNanoseconds = max(1, Int(Double(AnalysisConfig.hopSize) / rate * 1_000_000_000))
        timer.schedule(deadline: .now(), repeating: .nanoseconds(hopNanoseconds), leeway: .microseconds(250))
        timer.resume()
        return timer
    }
}

// 文件分析使用独立读指针。计时器只负责唤醒，进度始终由播放器决定。
enum FileAnalysisClock {
    static func start(url: URL, start: AVAudioFramePosition,
                      elapsed: @escaping @Sendable () -> TimeInterval?,
                      publish: @escaping @Sendable (RealtimeAudioFeatures) -> Void,
                      failure: @escaping @Sendable (String) -> Void) -> DispatchSourceTimer {
        let queue = DispatchQueue(label: "MotionPlayer.fileAnalysis", qos: .userInitiated)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        // 与系统分析一样，所有可变状态只在此串行队列中使用。
        var reader: FileAnalysisReader?
        var failed = false
        timer.setEventHandler {
            guard !failed, let seconds = elapsed(), seconds > 0 else { return }
            do {
                if reader == nil {
                    reader = try FileAnalysisReader(url: url, start: start, publish: publish)
                }
                try reader?.advance(to: seconds)
            } catch {
                failed = true
                failure(error.localizedDescription)
            }
        }
        timer.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .microseconds(500))
        timer.resume()
        return timer
    }
}

final class FileAnalysisReader {
    private let file: AVAudioFile
    private let start: AVAudioFramePosition
    private let rate: Double
    private let hop: AVAudioPCMBuffer
    private let analyzer = RealtimeAudioAnalyzer()

    init(url: URL, start: AVAudioFramePosition,
         publish: @escaping @Sendable (RealtimeAudioFeatures) -> Void) throws {
        let input = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = input.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(AnalysisConfig.hopSize))
        else { throw InputFailure("无法创建本地音频分析缓冲区。") }
        file = input
        self.start = start
        rate = format.sampleRate
        hop = buffer
        input.framePosition = start
        analyzer.reset(sampleRate: rate, channelCount: Int(format.channelCount))
        analyzer.onFeatures = publish
    }

    func advance(to elapsed: TimeInterval) throws {
        let step = AVAudioFramePosition(hop.frameCapacity)
        let target = min(file.length, start + AVAudioFramePosition(elapsed * rate))
        let window = AVAudioFramePosition(AnalysisConfig.fftSize)
        // 队列长时间未运行时只重建当前 FFT 窗，不回放过时的脉冲。
        if target - file.framePosition > max(2 * window, AVAudioFramePosition(rate * 0.08)) {
            file.framePosition = start + (target - start) / step * step - window
            analyzer.reset(sampleRate: rate, channelCount: Int(hop.format.channelCount))
        }
        while target - file.framePosition >= step {
            try file.read(into: hop, frameCount: hop.frameCapacity)
            guard hop.frameLength == hop.frameCapacity else { break }
            analyzer.process(buffer: hop, timestamp: Double(file.framePosition) / rate)
        }
    }
}

struct InputFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

protocol SystemSource: AnyObject {
    func stop()
}

@available(macOS 14.2, *)
final class OutputTap: SystemSource {
    private var tap: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "MotionPlayer.systemIO", qos: .userInteractive)
    private var timer: DispatchSourceTimer?

    private func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr { throw InputFailure(step + "失败（" + String(status) + "）。请检查系统录音权限和声音输出设备。") }
    }

    func start(publish: @escaping @Sendable (RealtimeAudioFeatures) -> Void) throws -> Double {
        var pid = getpid(), selfID: AudioObjectID = 0
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                              UInt32(MemoryLayout<pid_t>.size), &pid, &size, &selfID)
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: status == noErr && selfID != 0 ? [selfID] : [])
        description.name = "Motion Player · 系统音频"
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tap), "创建音频采集")
        var stream = AudioStreamBasicDescription()
        addr.mSelector = kAudioTapPropertyFormat
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioObjectGetPropertyData(tap, &addr, 0, nil, &size, &stream), "读取系统音频格式")
        guard stream.mFormatID == kAudioFormatLinearPCM, stream.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              stream.mBitsPerChannel == 32, stream.mSampleRate > 0 else { throw InputFailure("系统输出格式不可用，请切换声音输出设备后重试。") }
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: description.name,
            kAudioAggregateDeviceUIDKey: "com.motionplayer.capture." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true] as [String: Any]]
        ]
        try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device), "连接系统声音")
        var rate = stream.mSampleRate
        addr.mSelector = kAudioDevicePropertyNominalSampleRate
        size = UInt32(MemoryLayout<Double>.size)
        try check(AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &rate), "读取采样率")
        guard rate.isFinite, rate >= 8000, rate <= 384000 else { throw InputFailure("系统采样率不可用。") }
        let worker = AudioWorker(rate: rate, publish: publish)
        let inbox = worker.inbox
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, ioQueue) { @Sendable _, input, _, _, _ in
            inbox.push(input)
        }, "注册音频回调")
        guard let proc else { throw InputFailure("无法连接系统音频回调。") }
        try check(AudioDeviceStart(device, proc), "启动系统音频")
        timer = worker.start()
        return rate
    }

    func stop() {
        if let proc {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
            self.proc = nil
        }
        timer?.cancel()
        timer = nil
        if device != 0 { AudioHardwareDestroyAggregateDevice(device); device = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }
    deinit { stop() }
}
