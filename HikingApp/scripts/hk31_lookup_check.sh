#!/bin/sh
# CLI timings measure only cache lookup, never time to first content on iOS.
set -eu
base="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
cleanup_hk31_lookup() {
    for item in "$tmp/bench" "$tmp/Probe.swift" "$tmp/data/api.sqlite" "$tmp/data/api.sqlite-journal"; do
        if [ -f "$item" ]; then unlink "$item"; fi
    done
    if [ -d "$tmp/data" ]; then rmdir "$tmp/data"; fi
    rmdir "$tmp"
}
trap cleanup_hk31_lookup EXIT
cat > "$tmp/Probe.swift" <<'SWIFT'
import Foundation
@main struct Probe {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let api = HikingCache(root:root)
        let bypass = HikingCache(root:root,enabled:false)
        let key = HikingCacheKey(.api,scope:"public",parts:["replay"])
        let body = Data(("{\"name\":\"" + String(repeating:"x",count:256000) + "\"}").utf8)
        guard await api.store(body,for:key,generation:0) else { throw CocoaError(.fileWriteOutOfSpace) }
        for mode in ["disabled","disk","memory"] {
            var samples = [Double]()
            for _ in 0..<30 {
                if mode == "disk" { await api.memoryWarning() }
                let clock = ContinuousClock.now
                let value = await (mode == "disabled" ? bypass : api).read(key)
                let elapsed = clock.duration(to:.now).components
                guard mode == "disabled" ? (value == nil) : (value?.data == body) else { fatalError("wrong result") }
                samples.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            }
            let sorted = samples.sorted()
            print(String(format:"%@ n=30 p50=%.3fms p95=%.3fms",mode,sorted[14],sorted[28]))
        }
    }
}
SWIFT
xcrun swiftc -D DEBUG -default-isolation MainActor -swift-version 6 "$base/HikingAppClient/Core/Cache/HikingCache.swift" "$tmp/Probe.swift" -o "$tmp/bench"
"$tmp/bench" "$tmp/data"
