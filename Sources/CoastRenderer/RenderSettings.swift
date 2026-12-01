import CoastCore
import Foundation
import Metal

public enum RenderQuality: String, CaseIterable {
    case low, balanced, high

    func coverageSamples(on device: MTLDevice) -> Int {
        if self == .high && device.supportsFamily(.apple1) && device.supportsTextureSampleCount(4) { return 4 }
        if self != .low && device.supportsTextureSampleCount(2) { return 2 }
        return 1
    }

    var shadowSize: Int {
        switch self {
        case .low: return 1024
        case .balanced: return 2048
        case .high: return 4096
        }
    }
}

/// The loop begins at the live frame. Independent wave modes make whole forward cycles,
/// and the camera's two quadrature components return with the same velocity.
public struct FrameTiming {
    let camera: Double
    let motion: Double
    let lighting: Double
    let lateralOffset: Float
    let wavePhase: V4

    public init(seconds: Double, cameraSeconds: Double? = nil) {
        camera = cameraSeconds ?? seconds
        motion = seconds
        lighting = seconds
        lateralOffset = 0
        wavePhase = V4(Self.liveWaveTime(seconds), 0, 0, 0)
    }

    public init(start: Double, elapsed: Double, duration: Double, cameraSpeed: Double = 1) {
        let position = elapsed.truncatingRemainder(dividingBy: duration)
        let phase = 2 * Double.pi * position / duration
        motion = start + min(7, duration / (2 * .pi)) * sin(phase)
        camera = start + (motion - start) * cameraSpeed
        lighting = start
        lateralOffset = Float(min(0.23, duration * 0.009) * (1 - cos(phase)))
        wavePhase = V4(Self.liveWaveTime(start), Float(position), Float(duration), 0)
    }

    private static func liveWaveTime(_ seconds: Double) -> Float {
        Float((floor(seconds * 30) / 30).truncatingRemainder(dividingBy: 256))
    }
}
