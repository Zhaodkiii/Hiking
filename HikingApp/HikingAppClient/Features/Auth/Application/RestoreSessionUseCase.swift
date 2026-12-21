import Foundation

struct RestoreSessionUseCase: Sendable {
    let authRepository: any AuthRepository

    func execute() async -> SessionValidation {
        await authRepository.validateSession()
    }
}
