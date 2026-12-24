//
//  FileManager++.swift of MijickCamera
//
//  Created by Tomasz Kurylik. Sending ❤️ from Kraków!
//    - Mail: tomasz.kurylik@mijick.com
//    - GitHub: https://github.com/FulcrumOne
//    - Medium: https://medium.com/@mijick
//
//  Copyright ©2024 Mijick. All rights reserved.



// MARK: Prepare Place for Video Output

import Foundation

extension FileManager {
    static func prepareURLForVideoOutput() -> URL? {
        do {
            try CustomCameraFileStore.ensureTemporaryDirectory()
            return CustomCameraFileStore.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        } catch { return nil }
    }
}
