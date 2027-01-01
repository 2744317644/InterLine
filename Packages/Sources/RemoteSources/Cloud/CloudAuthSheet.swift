import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit
import InterLineCore

public enum CloudQRCode {
    public static func image(from string: String, scale: CGFloat = 8) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// 扫码 / 设备码授权面板：百度和阿里云盘都只直连官方接口，授权结果写入本机钥匙串。
public struct CloudAuthSheet: View {
    @EnvironmentObject private var cloud: CloudDriveStore
    @Environment(\.dismiss) private var dismiss
    public let provider: CloudProvider

    @State private var attempt = 0
    @State private var expired = false
    @State private var failure: String?
    @State private var statusText = ""
    @State private var qrImage: UIImage?
    @State private var qrURL: URL?
    @State private var userCode: String?
    @State private var verifyURL: URL?
    @State private var copied = false
    @State private var succeeded = false

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if succeeded {
                        successView
                    } else if expired {
                        expiredView
                    } else if let failure {
                        failureView(failure)
                    } else if provider == .aliyun {
                        aliyunView
                    } else {
                        baiduView
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("\(provider.displayName)授权")
            .navigationBarTitleDisplayMode(.inline)
            .glassNavigationContainer()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .adaptiveSheetDetents()
        .presentationDragIndicator(.visible)
        .task(id: attempt) {
            await run()
        }
    }

    // MARK: - 视图

    private var aliyunView: some View {
        VStack(spacing: 18) {
            if let qrImage {
                Image(uiImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 200, height: 200)
                    .padding(14)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityLabel("阿里云盘授权二维码")
            } else {
                ProgressView()
                    .frame(width: 200, height: 200)
            }
            Text(statusText.isEmpty ? "正在生成二维码…" : statusText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let qrURL {
                Button {
                    UIApplication.shared.open(qrURL)
                } label: {
                    Label("在浏览器中打开授权页", systemImage: "safari")
                }
                .buttonStyle(.bordered)
            }
            Text("使用阿里云盘 App 扫码并确认授权；二维码约 3 分钟内有效，过期后可重新获取。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var baiduView: some View {
        VStack(spacing: 16) {
            Text("打开百度网盘授权页并输入下方用户码")
                .font(.headline)
                .multilineTextAlignment(.center)
            if let userCode {
                Text(userCode)
                    .font(.system(size: 30, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel("用户码 \(userCode)")
                Button {
                    UIPasteboard.general.string = userCode
                    copied = true
                } label: {
                    Label(copied ? "已复制用户码" : "复制用户码", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
            } else {
                ProgressView()
                Text("正在获取用户码…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let verifyURL {
                Button {
                    UIApplication.shared.open(verifyURL)
                } label: {
                    Label("打开授权页面", systemImage: "safari")
                }
                .buttonStyle(.borderedProminent)
                .disabled(userCode == nil)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("1. 点击「打开授权页面」")
                Text("2. 登录百度账号并粘贴用户码")
                Text("3. 确认授权后返回，本页会自动完成登录")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            if !statusText.isEmpty {
                Text(statusText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var expiredView: some View {
        VStack(spacing: 14) {
            Image(systemName: "clock.badge.exclamationmark")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(statusText.isEmpty ? "授权已过期" : statusText)
                .font(.headline)
                .multilineTextAlignment(.center)
            Button("重新获取") {
                resetForRetry()
                attempt += 1
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.top, 30)
    }

    private func failureView(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 40))
                .foregroundStyle(.orange)
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
            Button("重试") {
                resetForRetry()
                attempt += 1
            }
            .buttonStyle(.bordered)
        }
        .padding(.top, 30)
    }

    private var successView: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.green)
            Text("已登录\(provider.displayName)")
                .font(.headline)
            ProgressView()
                .controlSize(.small)
        }
        .padding(.top, 40)
    }

    private func resetForRetry() {
        expired = false
        failure = nil
        statusText = ""
        copied = false
    }

    // MARK: - 流程

    @MainActor
    private func run() async {
        guard !succeeded else { return }
        guard let client = cloud.makeClient(for: provider) else {
            failure = CloudDriveError.notConfigured.localizedDescription
            return
        }
        resetForRetry()
        qrImage = nil
        qrURL = nil
        userCode = nil
        verifyURL = nil
        do {
            switch provider {
            case .baidu:
                try await runBaidu(client)
            case .aliyun:
                try await runAliyun(client)
            }
        } catch is CancellationError {
            return
        } catch let error as CloudDriveError {
            if Task.isCancelled { return }
            switch error {
            case .cancelled:
                return
            case .authorizationExpired:
                statusText = error.localizedDescription
                expired = true
            default:
                failure = error.localizedDescription
            }
        } catch {
            if Task.isCancelled { return }
            failure = error.localizedDescription
        }
    }

    @MainActor
    private func runBaidu(_ client: CloudDriveClient) async throws {
        guard let baidu = client as? BaiduPanClient else { throw CloudDriveError.notConfigured }
        let info = try await baidu.requestDeviceCode()
        userCode = info.userCode
        verifyURL = info.verificationURL
        statusText = "等待授权…"
        var interval = max(info.interval, 5)
        var transientFailures = 0
        let deadline = Date().addingTimeInterval(info.expiresIn)
        while !Task.isCancelled {
            if Date() >= deadline {
                statusText = "用户码已过期，请重新获取。"
                expired = true
                return
            }
            try await Task.sleep(for: .seconds(interval))
            if Task.isCancelled { return }
            let poll: BaiduTokenPoll
            do {
                poll = try await baidu.pollDeviceToken(info.deviceCode)
                transientFailures = 0
            } catch {
                try await handleTransientPollFailure(error, failures: &transientFailures)
                continue
            }
            switch poll {
            case .pending:
                continue
            case .slowDown:
                interval = min(interval + 5, 15)
            case .authorized:
                _ = await baidu.refreshAccountName()
                await finishSuccess()
                return
            }
        }
    }

    @MainActor
    private func runAliyun(_ client: CloudDriveClient) async throws {
        guard let aliyun = client as? AliyunPanClient else { throw CloudDriveError.notConfigured }
        statusText = "正在生成二维码…"
        let login = try await aliyun.requestQRLogin()
        qrImage = CloudQRCode.image(from: login.qrCodeURL.absoluteString)
        qrURL = login.qrCodeURL
        statusText = "请使用阿里云盘 App 扫描二维码"
        var transientFailures = 0
        let deadline = Date().addingTimeInterval(180)
        while !Task.isCancelled {
            if Date() >= deadline {
                statusText = "二维码已过期，请重新获取。"
                expired = true
                return
            }
            try await Task.sleep(for: .seconds(2))
            if Task.isCancelled { return }
            let status: AliyunQRLoginStatus
            do {
                status = try await aliyun.pollQRCodeStatus(sid: login.sid)
                transientFailures = 0
            } catch {
                try await handleTransientPollFailure(error, failures: &transientFailures)
                continue
            }
            switch status {
            case .waitLogin:
                statusText = "请使用阿里云盘 App 扫描二维码"
            case .scanSuccess:
                statusText = "已扫码，请在手机上确认授权"
            case .loginSuccess(let authCode):
                statusText = "已确认，正在完成登录…"
                try await aliyun.completeLogin(authCode: authCode, codeVerifier: login.codeVerifier)
                await finishSuccess()
                return
            case .expired:
                statusText = "二维码已过期，请重新获取。"
                expired = true
                return
            case .unknown:
                statusText = "等待授权…"
            }
        }
    }

    /// 轮询期间的网络抖动、限流与 5xx 短暂容忍并退避；拒绝授权、码失效、取消立即终止。
    @MainActor
    private func handleTransientPollFailure(_ error: Error, failures: inout Int) async throws {
        if error is CancellationError { throw CancellationError() }
        if Task.isCancelled { throw CancellationError() }
        let transient: Bool
        if let driveError = error as? CloudDriveError {
            switch driveError {
            case .network, .rateLimited:
                transient = true
            case .server(let code, _):
                transient = Int(code).map { (500..<600).contains($0) } ?? false
            case .authorizationDenied, .authorizationExpired:
                throw driveError
            default:
                transient = false
            }
        } else {
            transient = true
        }
        guard transient else { throw error }
        failures += 1
        guard failures <= Self.maxTransientPollFailures else { throw error }
        statusText = "网络波动，正在重试（\(failures)/\(Self.maxTransientPollFailures)）…"
        try? await Task.sleep(for: .seconds(min(Double(failures), 3)))
    }

    private static let maxTransientPollFailures = 4

    @MainActor
    private func finishSuccess() async {
        cloud.reload()
        succeeded = true
        try? await Task.sleep(for: .milliseconds(600))
        dismiss()
    }

    public init(
        provider: CloudProvider
    ) {
        self.provider = provider
    }
}
