import Foundation

/// Reads and writes the watch's Forge slots.
public struct FaceInstaller {
    public enum Progress: Equatable {
        case probing
        case readingVersion
        case settingName(String)
        case settingVersion(FaceVersion)
        case sending(percent: Int)
        case done(FaceVersion)
    }

    private let session: WatchSession

    public init(session: WatchSession) {
        self.session = session
    }

    /// Confirm the watch is listening on the command channel.
    public func probe() async throws {
        _ = try await session.request(target: Target.probe, timeout: 5)
    }

    /// Read the name and version of one slot.
    public func readSlot(_ slot: Slot) async throws -> SlotInfo {
        let nameFrame = try await session.request(
            target: Target.readName,
            payload: Data([slot.rawValue]),
            timeout: 3
        )
        let name = decodeSlotName(nameFrame.payload)

        var version: FaceVersion?
        if let versionFrame = try? await session.request(
            target: Target.readVersion,
            payload: Data([slot.rawValue]),
            timeout: 4
        ), versionFrame.payload.count >= 2 {
            let bytes = [UInt8](versionFrame.payload)
            version = FaceVersion(major: bytes[0], minor: bytes[1])
        }
        return SlotInfo(slot: slot, name: name, version: version)
    }

    /// Read every slot, A through D.
    public func readAllSlots() async throws -> [SlotInfo] {
        var out: [SlotInfo] = []
        for slot in Slot.allCases {
            out.append(try await readSlot(slot))
        }
        return out
    }

    /// Install a minified Forge script into a slot.
    ///
    /// The version is read from the slot and bumped, so each install supersedes
    /// what was there. Note that slot C holds the reference implementation's own
    /// companion face; this method does not reserve it, so decide in the UI
    /// which slots you let people overwrite.
    @discardableResult
    public func install(
        script: Data,
        name: String,
        to slot: Slot,
        onProgress: @escaping (Progress) -> Void = { _ in }
    ) async throws -> FaceVersion {
        guard !script.isEmpty else { throw OlleeError.scriptEmpty }
        guard script.count <= FaceLimits.maxScriptBytes else {
            throw OlleeError.scriptTooLarge(bytes: script.count)
        }
        guard let nameBytes = encodeFaceName(name) else { throw OlleeError.nameNotASCII }

        await session.resetStream()

        onProgress(.probing)
        try await probe()

        onProgress(.readingVersion)
        let current: FaceVersion
        if let frame = try? await session.request(
            target: Target.readVersion,
            payload: Data([slot.rawValue]),
            timeout: 4
        ), frame.payload.count >= 2 {
            let bytes = [UInt8](frame.payload)
            current = FaceVersion(major: bytes[0], minor: bytes[1])
        } else {
            current = FaceVersion(major: 1, minor: 0)
        }
        let next = current.bumped()

        onProgress(.settingName(name))
        var payload = Data([slot.rawValue])
        payload.append(nameBytes)
        _ = try await session.request(target: Target.setName, payload: payload, timeout: 5)

        onProgress(.settingVersion(next))
        _ = try await session.request(
            target: Target.setVersion,
            payload: Data([slot.rawValue, next.major, next.minor]),
            timeout: 5
        )

        let chunks = (script.count + FaceLimits.chunkBytes - 1) / FaceLimits.chunkBytes
        var lastPercent = -1
        for index in 0..<chunks {
            let start = index * FaceLimits.chunkBytes
            let end = min(start + FaceLimits.chunkBytes, script.count)
            let slice = script.subdata(in: start..<end)

            let percent = (index * 100 / chunks / 20) * 20
            if percent != lastPercent {
                onProgress(.sending(percent: percent))
                lastPercent = percent
            }

            let reply = try await session.request(
                target: Target.chunk,
                payload: chunkPayload(slot: slot, index: index,
                                      totalLength: script.count, data: slice),
                timeout: 6
            )
            // Each reply is [done, next index hi, next index lo]. The last one
            // must say done, or the slot holds a partial face.
            if index == chunks - 1 {
                guard reply.payload.first == 1 else { throw OlleeError.installIncomplete }
            }
        }

        onProgress(.done(next))
        return next
    }
}

/// Decode a slot name reply: ASCII with the space padding removed.
public func decodeSlotName(_ payload: Data) -> String {
    let text = String(data: payload, encoding: .ascii) ?? ""
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
}
