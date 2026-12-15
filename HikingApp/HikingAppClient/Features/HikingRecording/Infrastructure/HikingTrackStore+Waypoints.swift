import CoreLocation
import Foundation
import ImageIO
import SQLite3

extension HikingTrackStore {
    private var waypointPhotos: URL { directory.appendingPathComponent("WaypointPhotos", isDirectory: true) }

    func installWaypointStorage() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_waypoint (
                id TEXT PRIMARY KEY, hike TEXT NOT NULL REFERENCES hike(id) ON DELETE CASCADE,
                lat REAL NOT NULL, lon REAL NOT NULL, title TEXT NOT NULL, note TEXT NOT NULL,
                created REAL NOT NULL, symbol TEXT NOT NULL, has_photo INTEGER NOT NULL CHECK(has_photo IN (0,1)))
            """)
        try execute("CREATE INDEX IF NOT EXISTS waypoint_by_activity ON hike_waypoint(hike, created)")
        // Exclude concurrent writers while reclaiming files left by a terminated insert or delete.
        try execute("BEGIN IMMEDIATE")
        do {
            if FileManager.default.fileExists(atPath: waypointPhotos.path) {
                var live = Set<String>()
                try query("SELECT id FROM hike_waypoint WHERE has_photo=1") { live.insert(Self.text($0, 0)) }
                for url in try FileManager.default.contentsOfDirectory(at: waypointPhotos, includingPropertiesForKeys: nil)
                    where !live.contains(url.lastPathComponent) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func addWaypoint(to hike: String, title: String, note: String, symbol: String, location: CLLocation, photo: Data?, photoDigest: String? = nil, capture: HikingPhotoCapture? = nil) throws -> HikingWaypoint {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw HikingWaypointError.missingTitle }
        guard CLLocationCoordinate2DIsValid(location.coordinate), location.horizontalAccuracy >= 0 else { throw HikingWaypointError.invalidLocation }
        if let photo {
            guard let source = CGImageSourceCreateWithData(photo as CFData, nil),
                  CGImageSourceGetCount(source) > 0, CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil
            else { throw HikingWaypointError.invalidPhoto }
        }
        let id = UUID().uuidString
        let point = HikingWaypoint(id: id, coordinate: location.coordinate, title: name, note: note, createdAt: capture?.capturedAt ?? .now,
                                   photoURL: photo == nil ? nil : waypointPhotos.appendingPathComponent(id),
                                   symbol: symbol.isEmpty ? "mappin" : symbol)
        try execute("BEGIN IMMEDIATE")
        do {
            var active = false
            try query("SELECT 1 FROM hike WHERE id=? AND ended IS NULL", [.text(hike)]) { _ in active = true }
            guard active else { throw HikingWaypointError.inactive }
            if let photo, let url = point.photoURL {
                try FileManager.default.createDirectory(at: waypointPhotos, withIntermediateDirectories: true)
                try photo.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            try execute("""
                INSERT INTO hike_waypoint(id,hike,lat,lon,title,note,created,symbol,has_photo)
                VALUES (?,?,?,?,?,?,?,?,?)
                """, [.text(id), .text(hike), .number(point.coordinate.latitude), .number(point.coordinate.longitude),
                      .text(point.title), .text(note), .number(point.createdAt.timeIntervalSince1970), .text(point.symbol),
                      .number(photo == nil ? 0 : 1)])
            if photo != nil {
                try registerWaypointPhoto(hike: hike, id: id, digest: photoDigest)
                try recordCapture(capture, hike: hike, photoID: id)
            }
            try execute("COMMIT")
            return point
        } catch {
            if let url = point.photoURL { try? FileManager.default.removeItem(at: url) }
            try? execute("ROLLBACK")
            throw error
        }
    }

    func waypoints(for hike: String) throws -> [HikingWaypoint] {
        var result: [HikingWaypoint] = []
        try query("""
            SELECT id,lat,lon,title,note,created,symbol,has_photo FROM hike_waypoint WHERE hike=? ORDER BY created,id
            """, [.text(hike)]) { row in
            let id = Self.text(row, 0)
            let coordinate = CLLocationCoordinate2D(latitude: sqlite3_column_double(row, 1), longitude: sqlite3_column_double(row, 2))
            let url = sqlite3_column_int(row, 7) == 1 && UUID(uuidString: id) != nil ? waypointPhotos.appendingPathComponent(id) : nil
            result.append(HikingWaypoint(id: id, coordinate: coordinate, title: Self.text(row, 3), note: Self.text(row, 4),
                                         createdAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 5)),
                                         photoURL: url, symbol: Self.text(row, 6)))
        }
        return result
    }
}
