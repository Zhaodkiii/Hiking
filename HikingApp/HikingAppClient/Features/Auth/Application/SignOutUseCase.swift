import Foundation

struct SignOutUseCase: Sendable {
    let authRepository: any AuthRepository

    func execute(notifyServer: Bool = true) async throws {
        try await authRepository.signOut(notifyServer: notifyServer)
    }
}
