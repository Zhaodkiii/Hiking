import Foundation
import SQLite3

extension HikingTrackStore {
    func installDestinationStorage() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_destination (
                hike TEXT PRIMARY KEY REFERENCES hike(id) ON DELETE CASCADE,
                assignment TEXT NOT NULL,
                destination_id TEXT,
                display_name TEXT,
                CHECK (
                    (assignment='skipped' AND destination_id IS NULL AND display_name IS NULL) OR
                    (assignment IN ('manual','auto') AND destination_id IS NOT NULL AND display_name IS NOT NULL)
                )
            )
            """)
    }

    func destination(for recordID: String) throws -> HikingActivityDestination? {
        var result: HikingActivityDestination?
        try query("SELECT assignment,destination_id,display_name FROM hike_destination WHERE hike=?", [.text(recordID)]) { row in
            switch HikingActivityDestination.Assignment(rawValue: Self.text(row, 0)) {
            case .skipped: result = .skipped
            case .manual, .auto:
                if sqlite3_column_type(row, 1) != SQLITE_NULL, sqlite3_column_type(row, 2) != SQLITE_NULL,
                   let assignment = HikingActivityDestination.Assignment(rawValue: Self.text(row, 0)) {
                    result = .init(id: Self.text(row, 1), name: Self.text(row, 2), assignment: assignment)
                }
            case nil: break
            }
        }
        return result
    }

    func saveDestination(_ value: HikingActivityDestination, for recordID: String) throws {
        try requireFinishedRecord(recordID)
        try execute("""
            INSERT INTO hike_destination (hike,assignment,destination_id,display_name) VALUES (?,?,?,?)
            ON CONFLICT (hike) DO UPDATE SET assignment=excluded.assignment,destination_id=excluded.destination_id,
                display_name=excluded.display_name
            WHERE excluded.assignment != 'auto' OR hike_destination.assignment = 'auto'
            """, [.text(recordID), .text(value.assignment.rawValue), value.id.map(Value.text) ?? .null,
                  value.name.map(Value.text) ?? .null])
    }
}
