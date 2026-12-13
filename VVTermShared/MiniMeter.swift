import SwiftUI

struct MiniMeter: View {
    let value: Double
    let color: Color
    let track: Color

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(track)

            Capsule()
                .fill(color)
                .scaleEffect(x: min(max(value, 0), 1), y: 1, anchor: .leading)
        }
        .frame(height: 6)
    }
}
