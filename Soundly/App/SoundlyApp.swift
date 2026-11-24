//
//  SoundlyApp.swift
//  Soundly
//
//  Created by Marcus Curry on 3/18/26.
//

import FirebaseCore
import SwiftUI

@main
struct SoundlyApp: App {
    init() {
        FirebaseApp.configure()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
