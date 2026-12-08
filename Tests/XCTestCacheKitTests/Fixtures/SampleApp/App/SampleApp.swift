import SwiftUI
import Feature
import AppUI

@main
struct SampleApp: App {
    var body: some Scene { WindowGroup { Text(Feature.greeting + AppUI.style) } }
}
