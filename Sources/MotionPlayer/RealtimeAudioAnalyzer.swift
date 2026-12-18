import AVFoundation
import Accelerate
import Foundation

struct RealtimeAudioFeatures: Sendable {
    var timestamp: TimeInterval = 0
    var sampleRate: Double = 0
    var channelCount: Int = 0
    var bufferSize: Int = 0
    var fftSize: Int = 2048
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
    var onFeatures: ((RealtimeAudioFeatures) -> Void)?

    private let fftSize: Int
    private let hopSize: Int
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
    private var lastFeatureTime: TimeInterval = 0
    private var lastSpectrum: [Double]
    private var waveformHistory: [Double] = []

    init(fftSize: Int = 2048, hopSize: Int = 512) {
        self.fftSize = fftSize
        self.hopSize = hopSize
        sampleHistory = Array(repeating: 0, count: fftSize)
        previousMagnitudes = Array(repeating: 0, count: fftSize / 2)
        lastSpectrum = Array(repeating: 0, count: 96)
        waveformHistory.reserveCapacity(512)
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
        lastFeatureTime = 0
        waveformHistory.removeAll(keepingCapacity: true)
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

        appendWaveform(blockRMS)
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

    private func appendWaveform(_ value: Double) {
        waveformHistory.append(value)
        if waveformHistory.count > 240 { waveformHistory.removeFirst(waveformHistory.count - 240) }
    }

    private func analyzeWindow(timestamp: TimeInterval, peak: Double, rms: Double, leftRMS: Double, rightRMS: Double, stereoWidth: Double, correlation: Double) -> RealtimeAudioFeatures {
        guard let fftSetup else { return RealtimeAudioFeatures() }
        var input = [Float](repeating: 0, count: fftSize)
        for index in 0..<fftSize {
            let sourceIndex = (historyWriteIndex + index) % fftSize
            input[index] = sampleHistory[sourceIndex]
        }
        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        vDSP_vmul(input, 1, window, 1, &input, 1, vDSP_Length(fftSize))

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
                vDSP_fft_zrip(fftSetup, &split, 1, vDSP_Length(log2(Float(fftSize))), FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(fftSize / 2))
            }
        }

        let scale = 1.0 / Float(fftSize)
        for index in magnitudes.indices { magnitudes[index] = sqrt(max(0, magnitudes[index])) * scale * 2 }
        let binHz = sampleRate / Double(fftSize)
        let frequencyLimit = min(20_000.0, sampleRate / 2)
        let maxBin = min(magnitudes.count - 1, max(1, Int(frequencyLimit / binHz)))
        let bandsHz: [(Double, Double)] = [(20, 60), (60, 150), (150, 250), (250, 500), (500, 2_000), (2_000, 4_000), (4_000, 8_000), (8_000, 20_000)]
        var bands = [Double](repeating: 0, count: bandsHz.count)
        for band in bandsHz.indices {
            let low = max(1, Int(bandsHz[band].0 / binHz))
            let high = min(maxBin, max(low, Int(bandsHz[band].1 / binHz)))
            if low <= high {
                var value: Float = 0
                vDSP_maxv(Array(magnitudes[low...high]), 1, &value, vDSP_Length(high - low + 1))
                bands[band] = min(1, Double(value) * 8.0)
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
        let punch = min(1, hitBands[0] * 0.62 + onset * 0.72)

        let beatDetected = onset > max(0.24, activityThreshold())
        var bpm = estimateBPM(timestamp: timestamp, beatDetected: beatDetected)
        if bpm < 1 { bpm = 0 }
        let interval = bpm > 0 ? 60 / bpm : 0.5
        let phase = interval > 0 ? (timestamp.truncatingRemainder(dividingBy: interval) / interval) : 0
        let lastBeatDistance = lastBeatTime.map { timestamp - $0 } ?? 999
        let pulse = lastBeatDistance < 0.35 ? exp(-lastBeatDistance * 8) * min(1, onset + 0.35) : 0
        if beatDetected { lastBeatTime = timestamp }

        fastEnergy = fastEnergy.isFinite ? fastEnergy : energy
        mediumEnergy = mediumEnergy.isFinite ? mediumEnergy : energy
        slowEnergy = slowEnergy.isFinite ? slowEnergy : energy
        let silence = rms < 0.002 && peak < 0.008
        let bandDB = bands.map { $0 > 0 ? max(-78, 20 * log10($0)) : -78 }
        let spectrum = makeLogSpectrum(magnitudes: magnitudes, maxBin: maxBin, binHz: binHz)
        let waveform = makeWaveform()
        let peakDB = max(-78, 20 * log10(max(0.000_01, peak)))
        let rmsDB = max(-78, 20 * log10(max(0.000_01, rms)))
        let activity = min(1, normalizedFlux * 1.8 + min(1, onset * 0.6) + min(1, hitBands.reduce(0, +) / 3))
        let now = CACurrentMediaTime()
        let processingLatency = max(0, (now - timestamp) * 1000)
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

    private func makeLogSpectrum(magnitudes: [Float], maxBin: Int, binHz: Double) -> [Double] {
        let outputCount = 96
        var output = [Double](repeating: 0, count: outputCount)
        let minFrequency = 25.0
        let maxFrequency = max(200, min(20_000.0, sampleRate / 2))
        for index in 0..<outputCount {
            let a = minFrequency * pow(maxFrequency / minFrequency, Double(index) / Double(outputCount))
            let b = minFrequency * pow(maxFrequency / minFrequency, Double(index + 1) / Double(outputCount))
            let low = max(1, min(maxBin, Int(a / binHz)))
            let high = max(low, min(maxBin, Int(b / binHz)))
            var value: Float = 0
            vDSP_maxv(Array(magnitudes[low...high]), 1, &value, vDSP_Length(high - low + 1))
            output[index] = min(1, Double(value) * 8)
        }
        lastSpectrum = output
        return output
    }

    private func makeWaveform() -> [Double] {
        guard !waveformHistory.isEmpty else { return Array(repeating: 0, count: 96) }
        let count = 96
        return (0..<count).map { index in
            let source = Int(Double(index) / Double(count) * Double(waveformHistory.count))
            return waveformHistory[min(waveformHistory.count - 1, source)]
        }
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
