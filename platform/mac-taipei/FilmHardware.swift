import CoreML
import Metal
import MetalFX
import VideoToolbox

/// Device capabilities and code paths included in the full demo. Neither flag
/// indicates runtime use. The HUD takes live evidence from completed work.
struct FilmHardware {
    static let temporalName = "MetalFX · Temporal"
    static let denoiseName = "MetalFX · Temporal denoising"
    static let interpolationName = "MetalFX · Frame interpolation"

    static func capabilities(_ device: MTLDevice) -> [(name: String, supported: Bool, implemented: Bool)] {
        var cpu = false, gpu = false, neuralEngine = false
        for unit in MLModel.availableComputeDevices {
            switch unit {
            case .cpu: cpu = true
            case .gpu: gpu = true
            case .neuralEngine: neuralEngine = true
            @unknown default: break
            }
        }
        // Ray query support alone includes GPUs that implement traversal in software.
        let hardwareRays = device.supportsFamily(.apple9) && device.supportsRaytracing && device.supportsRaytracingFromRender
        #if BOO_FILM_TEMPORAL
        let temporalInBuild = true
        #else
        let temporalInBuild = false
        #endif
        return [
            ("Metal 4", device.supportsFamily(.metal4), true),
            ("Metal 4 · SIREN tensors", device.supportsFamily(.apple10), true),
            ("Metal RT · Hardware", hardwareRays, true),
            ("MetalFX · Spatial", MTLFXSpatialScalerDescriptor.supportsDevice(device), true),
            (temporalName, MTLFXTemporalScalerDescriptor.supportsDevice(device), temporalInBuild),
            (denoiseName, MTLFXTemporalDenoisedScalerDescriptor.supportsDevice(device), temporalInBuild),
            (interpolationName, MTLFXFrameInterpolatorDescriptor.supportsDevice(device), temporalInBuild),
            ("Core ML · CPU", cpu, true),
            ("Core ML · GPU", gpu, true),
            ("Core ML · Neural Engine", neuralEngine, true),
            ("VideoToolbox · H.264 encode", h264HardwareEncoder() == true, true),
            ("VideoToolbox · H.264 decode", VTIsHardwareDecodeSupported(kCMVideoCodecType_H264), true)
        ]
    }

    /// A failed enumeration gives no evidence of a hardware encoder. This
    /// query does not reserve a codec session or interfere with playback.
    static func h264HardwareEncoder() -> Bool? {
        var list: CFArray?
        guard VTCopyVideoEncoderList(nil, &list) == noErr,
              let entries = list as? [[String: Any]] else { return nil }
        return entries.contains { entry in
            let codec = entry[kVTVideoEncoderList_CodecType as String] as? NSNumber
            let hardware = entry[kVTVideoEncoderList_IsHardwareAccelerated as String] as? Bool
            return codec?.uint32Value == kCMVideoCodecType_H264 && hardware == true
        }
    }
}
