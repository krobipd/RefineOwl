// vtenc: Hardware-HEVC-Encoder (Werte wie HandBrake encvt.c, Preset "quality")
import Foundation
import VideoToolbox
import CoreMedia

struct Abschnittsfehler: Error, CustomStringConvertible { let text: String; var description: String { text } }

/// Weg der kodierten Bilder vom Encoder zur Datei
typealias Ausgang = AsyncThrowingStream<Paket, Error>

func makeEncoder(_ a: Aufruf, _ q: Quelle) -> VTCompressionSession {
    var sOpt: VTCompressionSession?
    let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: true] as CFDictionary
    guard VTCompressionSessionCreate(allocator: nil, width: Int32(q.w), height: Int32(q.h), codecType: kCMVideoCodecType_HEVC,
                                     encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                     outputCallback: nil, refcon: nil, compressionSessionOut: &sOpt) == noErr,
          let s = sOpt else { fail("Hardware-HEVC-Encoder nicht verfuegbar") }
    func setp(_ key: CFString, _ value: CFTypeRef, _ name: String) {
        let r = VTSessionSetProperty(s, key: key, value: value)
        if r != noErr { log("Hinweis: \(name) nicht gesetzt (\(r))") }
    }
    setp(kVTCompressionPropertyKey_RealTime, kCFBooleanFalse, "RealTime")
    setp(kVTCompressionPropertyKey_AllowTemporalCompression, kCFBooleanTrue, "AllowTemporalCompression")
    setp(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanTrue, "AllowFrameReordering")
    setp(kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: Int(q.fps.rounded()) * 10 + 1), "MaxKeyFrameInterval")
    setp(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanFalse, "PrioritizeEncodingSpeedOverQuality")
    setp(kVTCompressionPropertyKey_SuggestedLookAheadFrameCount, NSNumber(value: 16), "SuggestedLookAheadFrameCount")
    setp(kVTCompressionPropertyKey_ColorPrimaries, a.farbe.primaer as CFString, "ColorPrimaries")
    setp(kVTCompressionPropertyKey_TransferFunction, a.farbe.kurve as CFString, "TransferFunction")
    setp(kVTCompressionPropertyKey_YCbCrMatrix, a.farbe.matrix as CFString, "YCbCrMatrix")
    setp("ChromaLocationTopField" as CFString, a.chroma as CFString, "ChromaLocationTopField")
    setp("ChromaLocationBottomField" as CFString, a.chroma as CFString, "ChromaLocationBottomField")
    if let m = a.master { setp(kVTCompressionPropertyKey_MasteringDisplayColorVolume, m as CFData, "MasteringDisplayColorVolume") }
    if let c = a.cll { setp(kVTCompressionPropertyKey_ContentLightLevelInfo, c as CFData, "ContentLightLevelInfo") }
    setp(kVTCompressionPropertyKey_HDRMetadataInsertionMode, kVTHDRMetadataInsertionMode_None, "HDRMetadataInsertionMode")
    setp(kVTCompressionPropertyKey_PreserveDynamicHDRMetadata, kCFBooleanFalse, "PreserveDynamicHDRMetadata")
    setp(kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: q.fps), "ExpectedFrameRate")
    if let p = a.bildpunkt {
        setp(kVTCompressionPropertyKey_PixelAspectRatio, [kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: p.h,
                                                          kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: p.v] as CFDictionary, "PixelAspectRatio")
    }
    setp(kVTCompressionPropertyKey_Quality, NSNumber(value: a.qualitaet), "Quality")
    setp(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main10_AutoLevel, "ProfileLevel")
    guard VTCompressionSessionPrepareToEncodeFrames(s) == noErr else { fail("Encoder-Vorbereitung") }
    return s
}

func encodeFrame(_ s: VTCompressionSession, _ pb: CVPixelBuffer, _ pts: CMTime, _ dur: CMTime, _ ausgang: Ausgang.Continuation) {
    let r = VTCompressionSessionEncodeFrame(s, imageBuffer: pb, presentationTimeStamp: pts, duration: dur, frameProperties: nil, infoFlagsOut: nil) { st, _, sb in
        if st == noErr, let sb = sb {
            nonisolated(unsafe) let fertig = sb   // der Encoder gibt das Bild ab und fasst es nicht mehr an
            ausgang.yield(Paket(unsafeBuffer: fertig))
        } else { ausgang.finish(throwing: Abschnittsfehler(text: "Encoder-Status \(st)")) }
    }
    if r != noErr { fail("EncodeFrame \(r)") }
}
