import AudioToolbox
import CoreAudio
import Foundation

/// Apple's AUSoundIsolation effect (macOS 13+) in its standard Voice mode, rendered synchronously
/// on planar Float32 blocks. Isolate uses the unit's output. Reduce subtracts that output from the
/// input delayed by the unit's reported latency.
///
/// The component, formats and latency are discovered at runtime. `init` returns nil when the
/// unit is missing or rejects the format; callers then use the filter-based voice shaping.
package final class VoiceIsolationUnit {
    /// Rendering more than this per call fails with `kAudioUnitErr_TooManyFramesToProcess`.
    package static let maximumFrames = 1_024

    private static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: kAudioUnitSubType_AUSoundIsolation,
        componentManufacturer: kAudioUnitManufacturer_Apple,
        componentFlags: 0,
        componentFlagsMask: 0
    )

    private static let componentInstalled: Bool = {
        var description = VoiceIsolationUnit.componentDescription
        return AudioComponentFindNext(nil, &description) != nil
    }()

    /// Whether this Mac has the unit and the layout is one it renders. Surround layouts keep the filter path.
    package static func isAvailable(channels: Int) -> Bool {
        (1...2).contains(channels) && componentInstalled
    }

    package let channels: Int
    package let sampleRate: Double
    /// The unit's reported latency in frames. On macOS 26 this measured within one sample of the
    /// delay found by cross-correlating synthesised speech.
    package private(set) var latencyFrames = 0

    private let unit: AudioUnit
    private let output: UnsafeMutableAudioBufferListPointer
    private let outputStorage: UnsafeMutablePointer<Float>
    /// Input buffers for pulls that leave the buffer pointers to the callback.
    private let inputStorage: UnsafeMutablePointer<Float>
    private var source: UnsafePointer<Float>?
    private var sourceStride = 0
    private var sourceFrames = 0
    /// Frames of the current block already handed to the unit, so split pulls continue where the last ended.
    private var sourceOffset = 0
    private var sampleTime: Float64 = 0

    package init?(sampleRate: Double, channels: Int) {
        guard Self.isAvailable(channels: channels), sampleRate.isFinite, sampleRate > 0 else { return nil }
        var description = Self.componentDescription
        guard let component = AudioComponentFindNext(nil, &description) else { return nil }
        var instance: AudioUnit?
        guard AudioComponentInstanceNew(component, &instance) == noErr, let instance else { return nil }

        var format = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0
        )
        let formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var maximum = UInt32(Self.maximumFrames)
        // Voice is the standard model on every supported macOS release; High Quality Voice needs macOS 15.
        guard AudioUnitSetProperty(instance, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                                   &format, formatSize) == noErr,
              AudioUnitSetProperty(instance, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0,
                                   &format, formatSize) == noErr,
              AudioUnitSetProperty(instance, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                                   &maximum, UInt32(MemoryLayout<UInt32>.size)) == noErr,
              AudioUnitSetParameter(instance, kAUSoundIsolationParam_WetDryMixPercent, kAudioUnitScope_Global, 0,
                                    100, 0) == noErr,
              AudioUnitSetParameter(instance, kAUSoundIsolationParam_SoundToIsolate, kAudioUnitScope_Global, 0,
                                    AudioUnitParameterValue(kAUSoundIsolationSoundType_Voice), 0) == noErr
        else {
            AudioComponentInstanceDispose(instance)
            return nil
        }

        self.unit = instance
        self.channels = channels
        self.sampleRate = sampleRate
        outputStorage = .allocate(capacity: channels * Self.maximumFrames)
        outputStorage.initialize(repeating: 0, count: channels * Self.maximumFrames)
        inputStorage = .allocate(capacity: channels * Self.maximumFrames)
        inputStorage.initialize(repeating: 0, count: channels * Self.maximumFrames)
        output = AudioBufferList.allocate(maximumBuffers: channels)
        for channel in 0..<channels {
            output[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(Self.maximumFrames * 4),
                                          mData: UnsafeMutableRawPointer(outputStorage + channel * Self.maximumFrames))
        }

        // Every stored property is set, so a failure from here on is cleaned up by deinit.
        var callback = AURenderCallbackStruct(inputProc: { refCon, _, _, _, frames, data in
            guard let data else { return kAudio_ParamError }
            let unit = Unmanaged<VoiceIsolationUnit>.fromOpaque(refCon).takeUnretainedValue()
            return unit.provideInput(frames: Int(frames), to: UnsafeMutableAudioBufferListPointer(data))
        }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        var latency = 0.0
        var latencySize = UInt32(MemoryLayout<Double>.size)
        guard AudioUnitSetProperty(instance, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                   &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr,
              AudioUnitInitialize(instance) == noErr,
              AudioUnitGetProperty(instance, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0,
                                   &latency, &latencySize) == noErr,
              latency.isFinite, latency >= 0, latency < 2
        else { return nil }
        latencyFrames = Int((latency * sampleRate).rounded())
    }

    deinit {
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        free(output.unsafeMutablePointer)
        outputStorage.deinitialize(count: channels * Self.maximumFrames)
        outputStorage.deallocate()
        inputStorage.deinitialize(count: channels * Self.maximumFrames)
        inputStorage.deallocate()
    }

    package func reset() {
        AudioUnitReset(unit, kAudioUnitScope_Global, 0)
        sampleTime = 0
    }

    /// Renders `frames` (at most `maximumFrames`) of planar input into planar `destination`.
    /// Channel `c` starts at `pointer + c * stride` in both. Returns false if the unit failed,
    /// in which case `destination` holds silence.
    package func render(_ input: UnsafePointer<Float>, into destination: UnsafeMutablePointer<Float>,
                stride: Int, frames: Int) -> Bool {
        guard frames > 0, frames <= Self.maximumFrames else { return false }
        beginBlock(input, stride: stride, frames: frames)
        defer { endBlock() }
        for channel in 0..<channels {
            output[channel].mData = UnsafeMutableRawPointer(outputStorage + channel * Self.maximumFrames)
            output[channel].mDataByteSize = UInt32(frames * MemoryLayout<Float>.size)
        }
        var flags = AudioUnitRenderActionFlags()
        var timestamp = AudioTimeStamp()
        timestamp.mFlags = .sampleTimeValid
        timestamp.mSampleTime = sampleTime
        let status = AudioUnitRender(unit, &flags, &timestamp, 0, UInt32(frames), output.unsafeMutablePointer)
        sampleTime += Float64(frames)
        for channel in 0..<channels {
            let target = destination + channel * stride
            if status == noErr, let rendered = output[channel].mData?.assumingMemoryBound(to: Float.self) {
                for index in 0..<frames {
                    let value = rendered[index]
                    target[index] = value.isFinite ? value : 0
                }
            } else {
                target.update(repeating: 0, count: frames)
            }
        }
        return status == noErr
    }

    /// Makes `frames` of planar `input` the source for the unit's input pulls.
    package func beginBlock(_ input: UnsafePointer<Float>, stride: Int, frames: Int) {
        source = input
        sourceStride = stride
        sourceFrames = frames
        sourceOffset = 0
    }

    package func endBlock() { source = nil }

    /// Serves the unit's input pulls from the current block. A render may pull in several parts, so
    /// each pull continues from the previous one; frames past the block are silence. The unit must
    /// supply one non-interleaved buffer per channel. Buffers without memory get this unit's own,
    /// up to `maximumFrames`; others must hold the whole pull.
    package func provideInput(frames: Int, to buffers: UnsafeMutableAudioBufferListPointer) -> OSStatus {
        guard frames >= 0, buffers.count == channels else { return kAudio_ParamError }
        let byteCount = frames * MemoryLayout<Float>.size
        for (channel, buffer) in buffers.enumerated() {
            guard buffer.mNumberChannels == 1 else { return kAudio_ParamError }
            if buffer.mData == nil {
                guard frames <= Self.maximumFrames else { return kAudio_ParamError }
                buffers[channel].mData = UnsafeMutableRawPointer(inputStorage + channel * Self.maximumFrames)
            } else if Int(buffer.mDataByteSize) < byteCount {
                return kAudio_ParamError
            }
        }
        let available = source == nil ? 0 : max(0, min(frames, sourceFrames - sourceOffset))
        for (channel, buffer) in buffers.enumerated() {
            let data = buffer.mData!.assumingMemoryBound(to: Float.self)
            if let source, available > 0 {
                data.update(from: source + channel * sourceStride + sourceOffset, count: available)
            }
            if available < frames {
                (data + available).update(repeating: 0, count: frames - available)
            }
            buffers[channel].mDataByteSize = UInt32(byteCount)
        }
        sourceOffset += available
        return noErr
    }
}
