import Foundation
import ReadiumShared
import ReadiumStreamer
import InterLineCore
import CurlEngine

public enum ReadiumServiceError: LocalizedError {
    case invalidFileURL
    case notEPUB

    public var errorDescription: String? {
        switch self {
        case .invalidFileURL: return "无法访问该文件。"
        case .notEPUB: return "该文件不是有效的 EPUB。"
        }
    }
}

/// Readium 解析栈单例：AssetRetriever + PublicationOpener（EPUB 2/3）。
/// 纯本地打开文件，不发起任何网络请求。
public final class ReadiumService {
    public static let shared = ReadiumService()

    private let httpClient: HTTPClient
    private let assetRetriever: AssetRetriever
    private let publicationOpener: PublicationOpener

    private init() {
        httpClient = DefaultHTTPClient()
        assetRetriever = AssetRetriever(httpClient: httpClient)
        publicationOpener = PublicationOpener(
            parser: DefaultPublicationParser(
                httpClient: httpClient,
                assetRetriever: assetRetriever,
                pdfFactory: DefaultPDFDocumentFactory()
            )
        )
    }

    public func open(fileURL: URL) async throws -> Publication {
        guard let absoluteURL = FileURL(url: fileURL)?.anyURL.absoluteURL else {
            throw ReadiumServiceError.invalidFileURL
        }
        let asset = try await assetRetriever.retrieve(url: absoluteURL).get()
        guard asset.format.conformsTo(.epub) else {
            throw ReadiumServiceError.notEPUB
        }
        return try await publicationOpener.open(asset: asset, allowUserInteraction: false).get()
    }
}