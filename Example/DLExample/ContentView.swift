import DisplayLink
import SwiftUI

struct ContentView: View {
    @State var frame: Int = 0

    var body: some View {
        Text("DisplayLink Trigger: \(frame)")
            .monospacedDigit()
            .contentTransition(.numericText())
            .animation(.interactiveSpring, value: frame)
            .onDisplayLink { _ in
                frame += 1
            }
            .padding()
    }
}
