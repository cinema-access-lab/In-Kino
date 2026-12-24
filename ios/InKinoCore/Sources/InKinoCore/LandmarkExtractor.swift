// SPDX-License-Identifier: Apache-2.0
import Accelerate
import Foundation

/// Swift port of the spectral landmark extractor in shared/fingerprint_lab.py and
/// LandmarkExtractor.java. The STFT, whitening, peak, and landmark definitions must stay the same
/// in all three; the files in shared/testdata check that they agree. Apple's Accelerate framework
/// does the heavy arithmetic.
public enum LandmarkExtractor {
    public static let sampleRate = 11025
    public static let fftSize = 2048
    public static let hop = 256

    private static let bins = fftSize / 2 + 1
    private static let gaussRadius = 56
    /// Peaks are only looked for between about 250 Hz and 4 kHz.
    private static let searchedBins = 46..<745
    private static let ignored: Float = -1000

    // MARK: Resampling

    /// Converts 44,100 Hz to 11,025 Hz with the same filter as SciPy's resample_poly.
    public static func downsample44100(_ samples: [Int16]) -> [Float] {
        guard !samples.isEmpty else { return [] }
        let half = resampleFilter.count / 2
        let outputCount = (samples.count + 3) / 4
        // Silence on both sides, so the filter is centred on every fourth sample.
        var padded = [Double](repeating: 0, count: samples.count + 2 * half + 4)
        samples.withUnsafeBufferPointer { input in
            padded.withUnsafeMutableBufferPointer { output in
                vDSP_vflt16D(
                    input.baseAddress!, 1, output.baseAddress! + half, 1, vDSP_Length(input.count))
            }
        }
        vDSP.divide(padded, 32768, result: &padded)
        var output = [Double](repeating: 0, count: outputCount)
        vDSP_desampD(
            padded, 4, resampleFilter, &output, vDSP_Length(outputCount),
            vDSP_Length(resampleFilter.count))
        return vDSP.doubleToFloat(output)
    }

    /// Low-pass with a symmetric Kaiser window (beta 5) and 81 taps.
    private static let resampleFilter: [Double] = {
        let half = 40
        return (-half...half).map { offset in
            let position = Double(offset) / Double(half)
            let window =
                besselI0(5 * max(0, 1 - position * position).squareRoot()) / besselI0(5)
            let sinc =
                offset == 0
                ? 0.25 : sin(Double.pi * Double(offset) * 0.25) / (Double.pi * Double(offset))
            return sinc * window
        }
    }()

    private static func besselI0(_ x: Double) -> Double {
        // The series is accurate to much better than 1e-9 for x up to 5.
        var sum = 1.0
        var term = 1.0
        for j in 1...30 {
            term *= x * x / 4 / Double(j * j)
            sum += term
            if term < 1e-16 { break }
        }
        return sum
    }

    // MARK: Spectrum

    private static let window: [Double] = (0..<fftSize).map {
        Double(Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(fftSize - 1))))
    }

    /// Gaussian weights with a standard deviation of 14 bins.
    private static let gauss: [Double] = {
        let weights = (-gaussRadius...gaussRadius).map {
            exp(-0.5 * Double($0 * $0) / (14.0 * 14.0))
        }
        let sum = weights.reduce(0, +)
        return weights.map { $0 / sum }
    }()

    /// One value per frame and frequency bin, stored frame by frame.
    private struct Spectrogram {
        let frameCount: Int
        var levels: [Float]
        var whitened: [Float]
        var loudest: [Float]
    }

    private static func spectrogram(_ samples: [Float]) -> Spectrogram {
        let frameCount = samples.count < fftSize ? 0 : (samples.count - fftSize) / hop + 1
        var result = Spectrogram(
            frameCount: frameCount,
            levels: [Float](repeating: 0, count: frameCount * bins),
            whitened: [Float](repeating: ignored, count: frameCount * bins),
            loudest: [Float](repeating: 0, count: frameCount))
        let log2Size = vDSP_Length(fftSize.trailingZeroBitCount)
        guard frameCount > 0, let fft = vDSP_create_fftsetupD(log2Size, FFTRadix(kFFTRadix2))
        else { return result }
        defer { vDSP_destroy_fftsetupD(fft) }

        let half = fftSize / 2
        var windowed = [Double](repeating: 0, count: fftSize)
        var real = [Double](repeating: 0, count: half)
        var imaginary = [Double](repeating: 0, count: half)
        var level = [Double](repeating: 0, count: bins)
        var padded = [Double](repeating: 0, count: bins + 2 * gaussRadius)
        for frame in 0..<frameCount {
            for i in 0..<fftSize {
                windowed[i] = Double(samples[frame * hop + i]) * window[i]
            }
            real.withUnsafeMutableBufferPointer { realPointer in
                imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                    var split = DSPDoubleSplitComplex(
                        realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                    windowed.withUnsafeBytes { bytes in
                        vDSP_ctozD(
                            bytes.bindMemory(to: DSPDoubleComplex.self).baseAddress!, 2,
                            &split, 1, vDSP_Length(half))
                    }
                    vDSP_fft_zripD(fft, &split, 1, log2Size, FFTDirection(kFFTDirection_Forward))
                }
            }
            // The packed format keeps the highest bin in the first imaginary value, and all
            // values are twice the mathematical transform.
            let first = real[0]
            let last = imaginary[0]
            for bin in 0..<bins {
                let magnitude: Double
                switch bin {
                case 0: magnitude = abs(first) / 2
                case half: magnitude = abs(last) / 2
                default: magnitude = hypot(real[bin], imaginary[bin]) / 2
                }
                let decibels = Float(20 * log10(Double(max(1e-6, Float(magnitude)))))
                result.levels[frame * bins + bin] = decibels
                level[bin] = Double(decibels)
            }
            result.loudest[frame] = Float(vDSP.maximum(level))

            // Whitening: subtract the level smoothed over frequency, mirrored at both ends.
            for i in 0..<gaussRadius {
                padded[gaussRadius - 1 - i] = level[i]
                padded[gaussRadius + bins + i] = level[bins - 1 - i]
            }
            padded.replaceSubrange(gaussRadius..<(gaussRadius + bins), with: level)
            let smoothed = vDSP.convolve(padded, withKernel: gauss)
            for bin in searchedBins {
                result.whitened[frame * bins + bin] = Float(level[bin] - smoothed[bin])
            }
        }
        return result
    }

    // MARK: Peaks and landmarks

    private struct Peak {
        let time: Int
        let bin: Int
        let score: Float
    }

    /// At most two peaks for every four frames, in order of time and frequency.
    private static func findPeaks(_ spectrogram: Spectrogram) -> [Peak] {
        let frameCount = spectrogram.frameCount
        var peaks: [Peak] = []
        spectrogram.whitened.withUnsafeBufferPointer { whitened in
            func isLocalMaximum(_ time: Int, _ bin: Int, _ value: Float) -> Bool {
                for row in max(0, time - 3)...min(frameCount - 1, time + 3) {
                    for column in (bin - 5)...(bin + 5)
                    where whitened[row * bins + column] > value {
                        return false
                    }
                }
                return true
            }
            for cell in stride(from: 0, to: frameCount, by: 4) {
                var strongest: Peak?
                var second: Peak?
                for time in cell..<min(frameCount, cell + 4) {
                    let floor = spectrogram.loudest[time] - 48
                    for bin in searchedBins {
                        let value = whitened[time * bins + bin]
                        guard value > 5, spectrogram.levels[time * bins + bin] > floor,
                            isLocalMaximum(time, bin, value)
                        else { continue }
                        let peak = Peak(time: time, bin: bin, score: value)
                        if strongest == nil || value > strongest!.score {
                            second = strongest
                            strongest = peak
                        } else if second == nil || value > second!.score {
                            second = peak
                        }
                    }
                }
                peaks.append(contentsOf: [second, strongest].compactMap { $0 })
            }
        }
        return peaks.sorted { ($0.time, $0.bin) < ($1.time, $1.bin) }
    }

    /// Landmarks of mono audio at 11,025 Hz.
    public static func extract(_ samples: [Float]) -> Landmarks {
        let peaks = findPeaks(spectrogram(samples))
        var landmarks = Landmarks()
        for (index, anchor) in peaks.enumerated() {
            // Pair each peak with up to six later ones, 0.12 to 1.35 seconds away.
            var formed = 0
            for target in peaks[(index + 1)...] {
                let distance = target.time - anchor.time
                if distance > 59 { break }
                if distance < 5 || abs(anchor.bin - target.bin) < 7 { continue }
                landmarks.times.append(Int32(anchor.time))
                landmarks.hashes.append(
                    UInt32(anchor.bin / 4) << 16 | UInt32(target.bin / 4) << 8
                        | UInt32((distance + 1) / 2))
                formed += 1
                if formed == 6 { break }
            }
        }
        return landmarks
    }
}
