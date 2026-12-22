"""Exercise the real SQLite transaction in a temporary macOS Swift harness, not the user's cache."""

import signal
import subprocess
import tempfile
from pathlib import Path

SOURCE = (
    Path(__file__).resolve().parents[1] / "HikingAppClient/Core/Cache/HikingCache.swift"
)
SWIFT = r"""
import Darwin
import Foundation
nonisolated func crashPoint(_ step: String) {
    if CommandLine.arguments[1] == step { kill(getpid(), SIGKILL) }
}
@main struct Scenario {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[2])
        let cache = HikingCache(root:root)
        let key = HikingCacheKey(.api,scope:"public",parts:["test"])
        let stage = CommandLine.arguments[1]
        let version = CommandLine.arguments[3]
        let data = Data(("{\"id\":\"325bf77c-0038-4bed-8e5e-427877287e50\",\"data\":\"" +
                         String(repeating: version,count:500000) + "\"}").utf8)
        if stage == "verify" {
            let item = await cache.read(key)
            guard item?.data == data, item?.metadata["etag"] == version else { fatalError("mismatched pair") }
            let removed = try await cache.invalidateAPI([UUID(uuidString:"325bf77c-0038-4bed-8e5e-427877287e50")!])
            let size = try await cache.usage(.api)
            guard removed && size == 0 else { fatalError("dependency or quota mismatch") }
        } else {
            let written = await cache.store(data,for:key,generation:0,metadata:["etag":version])
            guard written else { fatalError("admission failed") }
        }
    }
}
"""


def main():
    text = SOURCE.read_text()
    for point, line, before in (
        ("before", 'try execute("BEGIN IMMEDIATE")', True),
        ("payload", "if key.category == .api, let json", True),
        ("indexed", 'try execute("COMMIT")', True),
        ("committed", 'try execute("COMMIT")', False),
    ):
        if text.count(line) != 1:
            raise RuntimeError("cache transaction changed, review crash hooks")
        hook = f'crashPoint("{point}")'
        text = text.replace(
            line,
            f"{hook}\n            {line}" if before else f"{line}\n            {hook}",
        )
    with tempfile.TemporaryDirectory(prefix="hk31-crash-") as temp:
        tmp = Path(temp)
        (tmp / "Store.swift").write_text(text)
        (tmp / "Scenario.swift").write_text(SWIFT)
        executable = tmp / "scenario"
        subprocess.run(
            [
                "xcrun",
                "swiftc",
                "-D",
                "DEBUG",
                "-default-isolation",
                "MainActor",
                "-swift-version",
                "6",
                "Store.swift",
                "Scenario.swift",
                "-o",
                executable,
            ],
            cwd=tmp,
            check=True,
        )
        for point in ["before", "payload", "indexed", "committed"]:
            folder = tmp / point
            subprocess.run([executable, "seed", folder, "v2"], check=True)
            killed = subprocess.run([executable, point, folder, "v3"], check=False)
            if killed.returncode != -signal.SIGKILL:
                raise RuntimeError(f"missing interruption at {point}")
            expected = "v3" if point == "committed" else "v2"
            subprocess.run([executable, "verify", folder, expected], check=True)
            print(point, "PASS", expected)


if __name__ == "__main__":
    main()
