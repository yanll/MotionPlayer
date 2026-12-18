import AppKit
import QuartzCore

// Compile with Sources/MotionPlayer/SpectrogramTiles.swift; no audio hardware required.
@main
struct CheckSpectrumRendering {
    static func main() {
        let bands = 512
        let columns = 6_001
        var samples = [UInt8](repeating: 0, count: bands * columns)
        for column in 0..<columns {
            for band in 0..<bands {
                samples[column * bands + band] = UInt8((column + band * 3) % 256)
            }
        }
        let start = CACurrentMediaTime()
        let tiles = SpectrogramTiles.make(samples: samples, bandCount: bands)
        precondition(tiles.count == 6 && tiles.last?.columnCount == 881, "Incomplete final tile")
        precondition(SpectrogramTiles.make(samples: [], bandCount: bands).isEmpty)

        // Validate pixel orientation, silence transparency and continuity across tile boundaries.
        for column in [0, 1, 1_023, 1_024, 1_025, 6_000] {
            let tile = tiles[column / SpectrogramTiles.columnsPerTile]
            let bytes = tile.image.dataProvider!.data! as Data
            for band in [0, 10, 255, 511] {
                let pixel = ((bands - 1 - band) * tile.columnCount + column - tile.firstColumn) * 4
                let value = samples[column * bands + band]
                precondition(bytes[pixel + 3] == (value <= 6 ? 0 : 255), "Invalid pixel mapping")
                if value > 6 {
                    let intensity = Double(value) / 255
                    let color = NSColor(calibratedHue: 0.68 - intensity * 0.62, saturation: 0.91,
                                        brightness: 0.16 + intensity * 0.84, alpha: 1).usingColorSpace(.deviceRGB)!
                    precondition(bytes[pixel] == UInt8((color.redComponent * 255).rounded()), "Wrong column or frequency")
                }
            }
        }
        print(String(format: "PASS: tile edges, frequency orientation, silence alpha; cache %.1f ms", (CACurrentMediaTime() - start) * 1_000))

        let tones: [Double] = [80, 1_000, 10_000]
        for (expectedBand, frequency) in tones.enumerated() {
            var waveforms = FrequencyWaveforms(sampleRate: 48_000, hopFrames: 480)
            for frame in 0..<48_007 {
                waveforms.append(Float(sin(2 * Double.pi * frequency * Double(frame) / 48_000) * 0.5))
            }
            waveforms.finish()
            precondition(waveforms.bands.allSatisfy { $0.count == 101 }, "Partial waveform interval was lost")
            let peaks = waveforms.bands.map { lane in
                lane[20..<90].reduce(Float(0)) { max($0, max(abs($1.minimum), abs($1.maximum))) }
            }
            for band in 0..<3 where band != expectedBand {
                precondition(peaks[expectedBand] > peaks[band] * 4, "Tone did not separate into its frequency band")
            }
            let waves = SpectrogramTiles.makeWaveforms(bands: waveforms.bands)
            precondition(waves.count == 1 && waves[0].image.height == 192)
        }
        print("PASS: low/mid/high tone separation, 10 ms envelopes, partial final interval, waveform cache")

        let context = CGContext(data: nil, width: 1_800, height: 570, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: 2, y: 2)
        context.interpolationQuality = .none
        for zoom: Double in [30, 120, 600] {
            var durations: [Double] = []
            var maximumDraws = 0
            for frame in 0..<360 {
                let time = 20 + Double(frame) / 120
                let halfSeconds = 450 / zoom
                let first = max(0, Int((time - halfSeconds) / 0.01))
                let last = min(columns, Int(ceil((time + halfSeconds) / 0.01)))
                let firstTile = first / SpectrogramTiles.columnsPerTile
                let lastTile = (last - 1) / SpectrogramTiles.columnsPerTile
                let frameStart = CACurrentMediaTime()
                context.clear(CGRect(x: 0, y: 0, width: 900, height: 285))
                for index in firstTile...lastTile {
                    let tile = tiles[index]
                    let x = 450 + (Double(tile.firstColumn) * 0.01 - time) * zoom
                    context.draw(tile.image, in: CGRect(x: x, y: 0, width: Double(tile.columnCount) * 0.01 * zoom, height: 285))
                }
                durations.append((CACurrentMediaTime() - frameStart) * 1_000)
                maximumDraws = max(maximumDraws, lastTile - firstTile + 1)
            }
            durations.sort()
            print(String(format: "%.0f px/s: at most %d image draws/frame; CoreGraphics render p50 %.2f ms, p95 %.2f ms", zoom, maximumDraws, durations[180], durations[342]))
        }
    }
}
