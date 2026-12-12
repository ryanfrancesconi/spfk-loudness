// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-loudness

import AudioToolbox
import Foundation

/// BS.1770 channel weights for a declared channel layout, or by channel count when none is declared.
enum ChannelMap {
    static let surroundWeight = 1.41

    /// One weight per channel, or `nil` when any label has no BS.1770 weighting here - ambisonics
    /// among them - and the default by channel count stands.
    ///
    /// Rear surrounds are weighted as surrounds: WAV's 5.1 mask declares its surrounds as rear.
    static func weights(for labels: [AudioChannelLabel]) -> [Double]? {
        var weights: [Double] = []

        for label in labels {
            switch label {
            case kAudioChannelLabel_Left, kAudioChannelLabel_LeftCenter,
                 kAudioChannelLabel_Right, kAudioChannelLabel_RightCenter,
                 kAudioChannelLabel_Center, kAudioChannelLabel_Mono:
                weights.append(1)
            case kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LFE2:
                weights.append(0)
            case kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_LeftSurroundDirect,
                 kAudioChannelLabel_RightSurround, kAudioChannelLabel_RearSurroundRight, kAudioChannelLabel_RightSurroundDirect:
                weights.append(surroundWeight)
            default:
                return nil
            }
        }

        return weights
    }

    /// libebur128's assumption for an undeclared layout: L R Ls Rs for four channels, L R C Ls Rs
    /// for five, otherwise WAV order (L R C LFE Ls Rs) with anything past six left out.
    static func defaultWeights(channelCount: Int) -> [Double] {
        switch channelCount {
        case 4: return [1, 1, surroundWeight, surroundWeight]
        case 5: return [1, 1, 1, surroundWeight, surroundWeight]
        default:
            let wavOrder: [Double] = [1, 1, 1, 0, surroundWeight, surroundWeight]
            return (0 ..< channelCount).map { $0 < wavOrder.count ? wavOrder[$0] : 0 }
        }
    }

    /// The label of each channel `layout` declares, expanding a layout tag or bitmap. `nil` when
    /// the layout names no channels individually.
    static func labels(of layout: UnsafePointer<AudioChannelLayout>) -> [AudioChannelLabel]? {
        let tag = layout.pointee.mChannelLayoutTag

        if tag == kAudioChannelLayoutTag_UseChannelDescriptions {
            return descriptions(of: layout).map { $0.map(\.mChannelLabel) }
        }

        if tag == kAudioChannelLayoutTag_UseChannelBitmap {
            return expand(property: kAudioFormatProperty_ChannelLayoutForBitmap, specifier: layout.pointee.mChannelBitmap.rawValue)
        }

        return expand(property: kAudioFormatProperty_ChannelLayoutForTag, specifier: tag)
    }

    /// Both specifiers - a layout tag and a channel bitmap - are 32-bit values.
    private static func expand(property: AudioFormatPropertyID, specifier: UInt32) -> [AudioChannelLabel]? {
        var specifier = specifier
        let specifierSize = UInt32(MemoryLayout<UInt32>.size)
        var size: UInt32 = 0

        guard AudioFormatGetPropertyInfo(property, specifierSize, &specifier, &size) == noErr, size > 0 else {
            return nil
        }

        let byteCount = max(Int(size), MemoryLayout<AudioChannelLayout>.size)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: MemoryLayout<AudioChannelLayout>.alignment)
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
        defer { raw.deallocate() }

        guard AudioFormatGetProperty(property, specifierSize, &specifier, &size, raw) == noErr else {
            return nil
        }

        let layout = raw.assumingMemoryBound(to: AudioChannelLayout.self)
        return descriptions(of: layout).map { $0.map(\.mChannelLabel) }
    }

    private static func descriptions(of layout: UnsafePointer<AudioChannelLayout>) -> [AudioChannelDescription]? {
        let count = Int(layout.pointee.mNumberChannelDescriptions)

        guard count > 0,
              let offset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions)
        else { return nil }

        let first = UnsafeRawPointer(layout).advanced(by: offset).assumingMemoryBound(to: AudioChannelDescription.self)
        return Array(UnsafeBufferPointer(start: first, count: count))
    }
}
