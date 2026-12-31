import Foundation
import InterLineCore
import CurlEngine
import ComicFeature
import EpubFeature

/// 维护者内置的开放平台应用凭证（可选）。
///
/// 行间不内置任何第三方（如 OpenList）的密钥。若希望普通用户「免配置」直接登录，请在这里填写
/// 你自己在开放平台申请的应用凭证并重新构建：
/// - 百度网盘开放平台：https://pan.baidu.com/union/console/applist （AppKey / SecretKey）
/// - 阿里云盘开放平台：https://www.alipan.com/developer/f （AppID，AppSecret 可留空）
///
/// 留空时保持「用户自行填写凭证」的默认行为。内置凭证会随安装包公开，请只使用你愿意公开的应用，
/// 并在开放平台里限制其权限与使用场景。
enum CloudBuiltInApps {
    static let baiduClientId = ""
    static let baiduClientSecret = ""
    static let aliyunClientId = ""
    static let aliyunClientSecret = ""

    static func credentials(for provider: CloudProvider) -> CloudCredentials? {
        let value: CloudCredentials
        switch provider {
        case .baidu:
            value = CloudCredentials(clientId: baiduClientId, clientSecret: baiduClientSecret)
        case .aliyun:
            value = CloudCredentials(clientId: aliyunClientId, clientSecret: aliyunClientSecret)
        }
        return value.isComplete(for: provider) ? value.trimmed : nil
    }

    /// 所有已填写完整的内置应用，可在测试中替换为假数据。
    static var all: [CloudProvider: CloudCredentials] {
        var result: [CloudProvider: CloudCredentials] = [:]
        for provider in CloudProvider.allCases {
            if let value = credentials(for: provider) { result[provider] = value }
        }
        return result
    }

    /// 用户自己保存的凭证优先；没有或填写不完整时回退到内置应用。
    /// 仅填写了起始目录/根文件夹 ID 时，内置应用沿用该目录设置。
    static func resolve(
        stored: CloudCredentials?,
        provider: CloudProvider,
        builtIn: [CloudProvider: CloudCredentials] = CloudBuiltInApps.all
    ) -> CloudCredentials? {
        let trimmedStored = stored?.trimmed
        if let trimmedStored, trimmedStored.isComplete(for: provider) { return trimmedStored }
        guard var fallback = builtIn[provider] else { return nil }
        if let rootPath = trimmedStored?.rootPath, !rootPath.isEmpty {
            fallback.rootPath = rootPath
        }
        return fallback.trimmed
    }
}
