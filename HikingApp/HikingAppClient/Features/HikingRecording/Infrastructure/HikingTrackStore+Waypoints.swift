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
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_waypoint_metrics (
                id TEXT PRIMARY KEY REFERENCES hike_waypoint(id) ON DELETE CASCADE,
                distance REAL, altitude REAL)
            """)
        // Exclude concurrent writers while reclaiming files left by a terminated insert or delete.
        try execute("BEGIN IMMEDIATE")
        do {
            if FileManager.default.fileExists(atPath: waypointPhotos.path) {
                var live = Set<String>()
                try query("SELECT id FROM hike_waypoint WHERE has_photo=1") { row in
                    let name = Self.text(row, 0)
                    live.insert(name)
                    live.insert(name + ".edits")
                }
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

    func addWaypoint(to hike: String, title: String, note: String, symbol: String, location: CLLocation, photo: Data?, photoDigest: String? = nil, capture: HikingPhotoCapture? = nil, distance: Double? = nil, markup: HikingPhotoMarkup? = nil) throws -> HikingWaypoint {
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
                                   symbol: symbol.isEmpty ? "mappin" : symbol, distanceMeters: distance,
                                   altitudeMeters: (0...15).contains(location.verticalAccuracy) && location.altitude.isFinite ? location.altitude : nil)
        try execute("BEGIN IMMEDIATE")
        do {
            var active = false
            try query("SELECT 1 FROM hike WHERE id=? AND ended IS NULL", [.text(hike)]) { _ in active = true }
            guard active else { throw HikingWaypointError.inactive }
            if let photo, let url = point.photoURL {
                try FileManager.default.createDirectory(at: waypointPhotos, withIntermediateDirectories: true)
                try markup?.write(to: url.appendingPathExtension("edits"))
                try photo.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            try execute("""
                INSERT INTO hike_waypoint(id,hike,lat,lon,title,note,created,symbol,has_photo)
                VALUES (?,?,?,?,?,?,?,?,?)
                """, [.text(id), .text(hike), .number(point.coordinate.latitude), .number(point.coordinate.longitude),
                      .text(point.title), .text(note), .number(point.createdAt.timeIntervalSince1970), .text(point.symbol),
                      .number(photo == nil ? 0 : 1)])
            try execute("INSERT INTO hike_waypoint_metrics(id,distance,altitude) VALUES(?,?,?)",
                        [.text(id), point.distanceMeters.map(Value.number) ?? .null, point.altitudeMeters.map(Value.number) ?? .null])
            if photo != nil {
                try registerWaypointPhoto(hike: hike, id: id, digest: photoDigest)
                try recordCapture(capture, hike: hike, photoID: id)
            }
            try execute("COMMIT")
            return point
        } catch {
            if let url = point.photoURL {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: url.appendingPathExtension("edits"))
            }
            try? execute("ROLLBACK")
            throw error
        }
    }

    func waypoints(for hike: String) throws -> [HikingWaypoint] {
        var result: [HikingWaypoint] = []
        try query("""
            SELECT w.id,lat,lon,title,note,created,symbol,has_photo,m.distance,m.altitude
            FROM hike_waypoint w LEFT JOIN hike_waypoint_metrics m ON m.id=w.id
            WHERE hike=? ORDER BY created,w.id
            """, [.text(hike)]) { row in
            let id = Self.text(row, 0)
            let coordinate = CLLocationCoordinate2D(latitude: sqlite3_column_double(row, 1), longitude: sqlite3_column_double(row, 2))
            let url = sqlite3_column_int(row, 7) == 1 && UUID(uuidString: id) != nil ? waypointPhotos.appendingPathComponent(id) : nil
            result.append(HikingWaypoint(id: id, coordinate: coordinate, title: Self.text(row, 3), note: Self.text(row, 4),
                                         createdAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 5)),
                                         photoURL: url, symbol: Self.text(row, 6),
                                         distanceMeters: sqlite3_column_type(row, 8) == SQLITE_NULL ? nil : sqlite3_column_double(row, 8),
                                         altitudeMeters: sqlite3_column_type(row, 9) == SQLITE_NULL ? nil : sqlite3_column_double(row, 9)))
        }
        return result
    }

    func changeWaypoint(hike: String, id: String, edits: (title: String, note: String)?) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            let key: [Value] = [.text(hike), .text(id)]
            var found = false
            try query("""
                SELECT 1 FROM hike_waypoint w JOIN hike h ON w.hike=h.id
                WHERE w.hike=? AND w.id=? AND h.ended IS NULL
                """, key) { _ in found = true }
            guard found else { throw HikingWaypointError.inactive }
            if let edits {
                guard !edits.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw HikingWaypointError.missingTitle }
                try execute("UPDATE hike_waypoint SET title=?,note=? WHERE hike=? AND id=?",
                            [.text(edits.title), .text(edits.note)] + key)
            } else {
                try execute("""
                    INSERT OR IGNORE INTO hike_file_cleanup(hike,kind,resource)
                    SELECT hike,'marker',id FROM hike_waypoint WHERE hike=? AND id=? AND has_photo=1
                    """, key)
                try execute("DELETE FROM hike_photo_capture WHERE hike=? AND photo_id=?", key)
                try execute("DELETE FROM hike_photo_transfer WHERE hike=? AND photo_id=? AND waypoint=1", key)
                try execute("DELETE FROM hike_waypoint WHERE hike=? AND id=?", key)
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        if edits == nil { try? runPendingCleanup() }
    }
}
