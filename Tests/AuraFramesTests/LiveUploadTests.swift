import AuraFramesAPI
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import AuraFrames

// Opt-in upload round trip: uploadPhoto, then select_asset, then remove_asset. Needs the live credentials plus
// AURA_ALLOW_UPLOAD=1 and AURA_FRAME_ID, so it never writes to a frame you didn't name.
//
// Side effects: a small generated JPEG stays in S3 with public read, as the app's uploads do, and one asset
// record stays on the account (the spec has no delete endpoint yet). The asset is taken off the frame
// afterwards, but selecting it may post an "added a photo" activity and push to the frame's members.

@Suite(
    "Live API (upload)",
    .serialized,
    .enabled(
        if: LiveEnvironment.credentials != nil && LiveEnvironment.pinnedFrameId != nil
            && ProcessInfo.processInfo.environment["AURA_ALLOW_UPLOAD"] == "1",
        "Set AURA_ALLOW_UPLOAD=1 and AURA_FRAME_ID along with the credentials to run"
    )
)
struct LiveUploadTests {
    @Test("uploadPhoto registers an asset that can be put on and taken off a frame")
    func uploadSelectRemove() async throws {
        let (client, session) = try await LiveContext.shared.client()
        let frameId = try #require(LiveEnvironment.pinnedFrameId)
        let localIdentifier = "auraframes-swift-test-\(UUID().uuidString.lowercased())"

        let assetId: String
        do {
            assetId = try await client.uploadPhoto(
                try testJPEG(), localIdentifier: localIdentifier, width: 160, height: 120,
                originalFileName: "auraframes-swift-test.jpg")
        } catch {
            throw LiveFailure("uploadPhoto", describe(error))
        }

        let assets = Components.RequestBodies.AssetList.json(.init(assets: [
            .case1(.init(assetId: assetId, userId: session.userId)),
        ]))
        _ = try await call("selectFrameAssets", {
            try await client.api.selectFrameAssets(path: .init(frameId: frameId), body: assets)
        }) { try $0.ok }
        do {
            // select_asset is applied asynchronously; the Python suite saw 3-5 s.
            let selected = try await poll { try await isSelected(client, frameId, assetId, session.userId) }
            #expect(selected, "uploaded asset never showed as selected on the frame")
        } catch {
            throw LiveFailure("frameAssets", describe(error))
        }

        _ = try await call("removeFrameAssets", {
            try await client.api.removeFrameAssets(path: .init(frameId: frameId), body: assets)
        }) { try $0.ok }
        let removed = try await poll { try await !isSelected(client, frameId, assetId, session.userId) }
        #expect(removed, "asset still on the frame after remove_asset; remove it in the app")
    }
}

private func isSelected(_ client: AuraClient, _ frameId: String, _ assetId: String, _ userId: String) async throws -> Bool {
    for try await page in client.frameAssets(frameId: frameId, filter: .selected, userId: userId)
    where (page.assets ?? []).contains(where: { $0.value1.id == assetId }) {
        return true
    }
    return false
}

/// Calls `check` every 3 s until it's true or 30 s pass.
private func poll(_ check: () async throws -> Bool) async throws -> Bool {
    for _ in 0..<10 {
        if try await check() {
            return true
        }
        try await Task.sleep(for: .seconds(3))
    }
    return try await check()
}

/// A small gradient JPEG, with random bytes after the end marker so the server can't dedupe it by MD5.
private func testJPEG() throws -> Data {
    let context = try #require(CGContext(
        data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let colors = [CGColor(red: 1, green: 0.7, blue: 0.3, alpha: 1), CGColor(red: 0.9, green: 0.3, blue: 0.4, alpha: 1)]
    let gradient = try #require(CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil))
    context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 160, y: 120), options: [])
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data + Data((0..<16).map { _ in UInt8.random(in: 0...255) })
}
