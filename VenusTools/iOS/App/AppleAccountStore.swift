import AuthenticationServices
import Combine
import Foundation
import Security

struct AppleAccountProfile: Codable, Equatable {
    let userID: String
    let name: String?
}

@MainActor
final class AppleAccountStore: ObservableObject {
    static let isSignInEnabled = Bundle.main.object(forInfoDictionaryKey: "VenusSignInWithApple") as? String == "YES"

    @Published private(set) var profile: AppleAccountProfile?
    @Published private(set) var errorMessage: String?
    private var sessionVersion = UUID()

    func prepareSignIn(_ request: ASAuthorizationAppleIDRequest) {
        errorMessage = nil
        request.requestedScopes = [.fullName]
    }

    func completeSignIn(_ result: Result<ASAuthorization, Error>) {
        guard Self.isSignInEnabled else { return }
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  !credential.user.isEmpty else {
                errorMessage = "Apple 未返回账户信息，请重试。"
                return
            }
            let name = credential.fullName?.formatted().trimmingCharacters(in: .whitespacesAndNewlines)
            let profile = AppleAccountProfile(userID: credential.user, name: name?.isEmpty == false ? name : nil)
            do {
                try AppleAccountKeychain.save(profile)
                replaceSession(with: profile)
            } catch {
                errorMessage = "无法保存登录状态，请解锁设备后重试。"
            }
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code != .canceled {
                errorMessage = "Apple 登录失败，请重试。"
            }
        }
    }

    func refresh() async {
        guard Self.isSignInEnabled, let savedProfile = try? AppleAccountKeychain.read() else { return }
        let checkedVersion = sessionVersion
        // Apple can return .notFound alongside an error, so use the callback's state.
        let state = await withCheckedContinuation { continuation in
            ASAuthorizationAppleIDProvider().getCredentialState(forUserID: savedProfile.userID) { state, _ in
                continuation.resume(returning: state)
            }
        }
        guard !Task.isCancelled, checkedVersion == sessionVersion else { return }

        switch state {
        case .authorized:
            if profile != savedProfile { profile = savedProfile }
        case .revoked, .notFound, .transferred:
            replaceSession(with: nil)
            try? AppleAccountKeychain.remove()
        @unknown default:
            break
        }
    }

    func signOut() {
        do {
            try AppleAccountKeychain.remove()
            replaceSession(with: nil)
        } catch {
            errorMessage = "无法退出登录，请解锁设备后重试。"
        }
    }

    private func replaceSession(with profile: AppleAccountProfile?) {
        sessionVersion = UUID()
        self.profile = profile
        errorMessage = nil
    }
}

@MainActor
private enum AppleAccountKeychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Venus") + ".account",
        kSecAttrAccount as String: "apple"
    ]

    static func read() throws -> AppleAccountProfile? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw StorageError.unavailable }
        return try JSONDecoder().decode(AppleAccountProfile.self, from: data)
    }

    static func save(_ profile: AppleAccountProfile) throws {
        let data = try JSONEncoder().encode(profile)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw StorageError.unavailable }
    }

    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError.unavailable }
    }

    private enum StorageError: Error { case unavailable }
}
