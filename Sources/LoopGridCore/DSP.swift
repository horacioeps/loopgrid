import Accelerate
import Foundation

/// FFT real con ventana de Hann sobre Accelerate. Una instancia por hilo: reutiliza sus buffers.
final class RealFFT {
    let size: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let window: [Float]
    private let windowed: UnsafeMutablePointer<Float>
    private let realp: UnsafeMutablePointer<Float>
    private let imagp: UnsafeMutablePointer<Float>

    init(size: Int) {
        precondition(size > 0 && size & (size - 1) == 0, "FFT size must be a power of two")
        self.size = size
        log2n = vDSP_Length(log2(Double(size)))
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        windowed = .allocate(capacity: size)
        realp = .allocate(capacity: size / 2)
        imagp = .allocate(capacity: size / 2)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        windowed.deallocate()
        realp.deallocate()
        imagp.deallocate()
    }

    /// Magnitudes de los bins 0..<size/2 del tramo `samples[offset..<offset+size]`.
    /// Si el tramo se sale del array, se rellena con ceros.
    func magnitudes(_ samples: [Float], offset: Int, into out: inout [Float]) {
        let available = max(0, min(size, samples.count - offset))
        samples.withUnsafeBufferPointer { src in
            if available > 0 {
                vDSP_vmul(src.baseAddress! + offset, 1, window, 1, windowed, 1, vDSP_Length(available))
            }
            if available < size {
                (windowed + available).update(repeating: 0, count: size - available)
            }
        }
        var split = DSPSplitComplex(realp: realp, imagp: imagp)
        windowed.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) { complex in
            vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(size / 2))
        }
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
        if out.count != size / 2 { out = [Float](repeating: 0, count: size / 2) }
        out.withUnsafeMutableBufferPointer { dst in
            vDSP_zvabs(&split, 1, dst.baseAddress!, 1, vDSP_Length(size / 2))
        }
        // En el formato empaquetado de zrip, imagp[0] es Nyquist: el DC queda solo con su parte real.
        out[0] = abs(realp[0])
    }
}

enum DSP {
    static func peak(_ x: [Float]) -> Float {
        guard !x.isEmpty else { return 0 }
        return vDSP.maximumMagnitude(x)
    }

    static func rms(_ x: ArraySlice<Float>) -> Float {
        guard !x.isEmpty else { return 0 }
        return x.withUnsafeBufferPointer { vDSP.rootMeanSquare($0) }
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return .nan }
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : 0.5 * (s[s.count / 2 - 1] + s[s.count / 2])
    }

    /// Interpolación parabólica del máximo en i: devuelve el desplazamiento fraccionario (-0.5...0.5).
    static func parabolicOffset(_ a: Double, _ b: Double, _ c: Double) -> Double {
        let den = a - 2 * b + c
        guard abs(den) > 1e-12 else { return 0 }
        return max(-0.5, min(0.5, 0.5 * (a - c) / den))
    }

    static func pearson(_ x: [Double], _ y: [Double]) -> Double {
        let n = Double(x.count)
        let mx = x.reduce(0, +) / n
        let my = y.reduce(0, +) / n
        var num = 0.0, dx2 = 0.0, dy2 = 0.0
        for i in 0..<x.count {
            let dx = x[i] - mx, dy = y[i] - my
            num += dx * dy
            dx2 += dx * dx
            dy2 += dy * dy
        }
        let den = (dx2 * dy2).squareRoot()
        return den == 0 ? 0 : num / den
    }
}
