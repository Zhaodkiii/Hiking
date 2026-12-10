import Foundation

struct HikingManagedRouteInput: Encodable, Equatable {
    let destinationId: String
    let title: String
    let description: String
    let difficulty: String
    let coverage: String
    let routeType: String
    let estimatedDurationS: Int?
    let ascentM: Int?
    let segments: [[[Double]]]
    let reason: String
}
