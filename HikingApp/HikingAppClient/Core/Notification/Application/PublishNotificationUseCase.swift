@MainActor
struct PublishNotificationUseCase {
    let deliveryCoordinator: NotificationDeliveryCoordinator

    func execute(_ intent: NotificationIntent) {
        deliveryCoordinator.publish(intent)
    }
}
