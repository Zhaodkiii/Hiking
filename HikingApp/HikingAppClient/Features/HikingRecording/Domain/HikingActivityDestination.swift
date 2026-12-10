import Foundation

struct HikingActivityDestination: Equatable {
    enum Assignment: String {
        case manual, auto, skipped
    }

    let assignment: Assignment
    let id: String?
    let name: String?

    init(id: String, name: String, assignment: Assignment = .manual) {
        self.assignment = assignment
        self.id = id
        self.name = name
    }

    private init() {
        assignment = .skipped
        id = nil
        name = nil
    }

    static let skipped = Self()
}
