import Foundation

/// Reassembles frames from the NUS notification byte stream.
///
/// Notifications arrive in MTU-sized pieces with no guarantee that a frame
/// starts or ends on a notification boundary, so bytes are buffered until a
/// complete, length-prefixed frame is available. Mirrors the watch's own
/// receive path: a length field outside the accepted range resets the buffer
/// rather than stalling the link.
public struct Reassembler {
    private var buffer = Data()

    public init() {}

    public mutating func reset() { buffer.removeAll(keepingCapacity: true) }

    /// Feed received bytes; returns every complete frame they completed, in order.
    public mutating func ingest(_ incoming: Data) -> [Frame] {
        buffer.append(incoming)
        var frames: [Frame] = []

        while buffer.count >= 2 {
            let bytes = [UInt8](buffer)
            let lengthField = Int(bytes[0]) << 8 | Int(bytes[1])

            guard lengthField >= Frame.minLengthField, lengthField <= Frame.maxLengthField else {
                reset()
                break
            }
            let total = lengthField + 2
            guard bytes.count >= total else { break }

            if let frame = Frame.parse(Data(bytes[0..<total])) {
                frames.append(frame)
            }
            buffer = Data(bytes[total...])
        }
        return frames
    }
}
