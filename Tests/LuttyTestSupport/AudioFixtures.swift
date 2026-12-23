import AVFoundation
import Foundation
import Testing

/// Interleaved Float32 samples as a decoder would deliver them, starting at `frame`.
public func makePCMSampleBuffer(_ samples: [Float], at frame: Int64, rate: Double = 48_000,
                                channels: Int = 1) throws -> CMSampleBuffer {
    try makePCMSampleBuffer(samples, at: CMTime(value: frame, timescale: CMTimeScale(rate)), rate: rate, channels: channels)
}

public func makePCMSampleBuffer(_ samples: [Float], at time: CMTime, rate: Double = 48_000,
                                channels: Int = 1) throws -> CMSampleBuffer {
    let frameBytes = UInt32(channels * MemoryLayout<Float>.stride)
    var stream = AudioStreamBasicDescription(
        mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: frameBytes, mFramesPerPacket: 1, mBytesPerFrame: frameBytes,
        mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
    var description: CMAudioFormatDescription?
    try #require(CMAudioFormatDescriptionCreate(
        allocator: nil, asbd: &stream, layoutSize: 0, layout: nil, magicCookieSize: 0,
        magicCookie: nil, extensions: nil, formatDescriptionOut: &description) == noErr)
    let format = try #require(description)
    let size = samples.count * MemoryLayout<Float>.stride
    var data: CMBlockBuffer?
    try #require(CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil,
        customBlockSource: nil, offsetToData: 0, dataLength: size,
        flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &data) == kCMBlockBufferNoErr)
    let block = try #require(data)
    let copy = samples.withUnsafeBytes {
        CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: size)
    }
    try #require(copy == kCMBlockBufferNoErr)
    var buffer: CMSampleBuffer?
    try #require(CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: samples.count / channels,
        presentationTimeStamp: time, packetDescriptions: nil,
        sampleBufferOut: &buffer) == noErr)
    return try #require(buffer)
}

/// The amplitude of one frequency in mono samples, by the Goertzel algorithm. A steady sine reads its own amplitude.
public func toneAmplitude(_ samples: some Collection<Float>, frequency: Double, rate: Double = 48_000) -> Double {
    let coefficient = 2 * cos(2 * Double.pi * frequency / rate)
    var previous = 0.0, earlier = 0.0
    for sample in samples {
        (previous, earlier) = (Double(sample) + coefficient * previous - earlier, previous)
    }
    let power = previous * previous + earlier * earlier - coefficient * previous * earlier
    return 2 * max(0, power).squareRoot() / Double(max(1, samples.count))
}

/// The loudest frequency in the middle of mono samples, within about 5 Hz.
public func dominantFrequency(in samples: [Float], rate: Double = 48_000, range: ClosedRange<Double>) -> Double {
    let count = min(samples.count, 8_192)
    let start = (samples.count - count) / 2
    let window = samples[start..<(start + count)]
    var best = (frequency: range.lowerBound, amplitude: -1.0)
    for frequency in stride(from: range.lowerBound, through: range.upperBound, by: 4) {
        let amplitude = toneAmplitude(window, frequency: frequency, rate: rate)
        if amplitude > best.amplitude { best = (frequency, amplitude) }
    }
    return best.frequency
}
