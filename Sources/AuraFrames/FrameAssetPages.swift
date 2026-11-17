import AuraFramesAPI
import Foundation

public typealias FrameAssetFilter = Operations.GetFrameAssets.Input.Query.FilterPayload
public typealias AssetListPage = Components.Schemas.AssetListResponse

extension AuraClient {
    /// Pages of a frame's assets, following `next_page_cursor` until the server stops returning one.
    ///
    /// With `userId` set, the server filters each page *after* fetching it, so a page can be empty
    /// while more results follow. Empty pages are skipped rather than treated as the end.
    public func frameAssets(
        frameId: String,
        filter: FrameAssetFilter? = nil,
        userId: String? = nil,
        pageSize: Int = 50
    ) -> FrameAssetPages {
        FrameAssetPages(client: self, frameId: frameId, filter: filter, userId: userId, pageSize: pageSize)
    }
}

public struct FrameAssetPages: AsyncSequence, Sendable {
    public typealias Element = AssetListPage

    let client: AuraClient
    let frameId: String
    let filter: FrameAssetFilter?
    let userId: String?
    let pageSize: Int

    public func makeAsyncIterator() -> Iterator {
        Iterator(pages: self)
    }

    public struct Iterator: AsyncIteratorProtocol {
        let pages: FrameAssetPages
        var cursor: String?
        var finished = false

        init(pages: FrameAssetPages) {
            self.pages = pages
        }

        public mutating func next() async throws -> AssetListPage? {
            while !finished {
                let page = try await fetch()
                cursor = page.nextPageCursor
                if cursor?.isEmpty ?? true {
                    finished = true
                }
                if !(page.assets ?? []).isEmpty {
                    return page
                }
            }
            return nil
        }

        private func fetch() async throws -> AssetListPage {
            let output = try await pages.client.api.getFrameAssets(
                path: .init(frameId: pages.frameId),
                query: .init(filter: pages.filter, userId: pages.userId, limit: pages.pageSize, cursor: cursor)
            )
            switch output {
            case .ok(let ok):
                return try ok.body.json
            case .default(let status, _):
                throw AuraError.unexpectedStatus(status)
            }
        }
    }
}
