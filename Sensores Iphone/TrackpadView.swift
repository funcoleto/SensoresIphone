import SwiftUI
import SensoresCore

struct TrackpadView: View {
    var onCommand: (MouseCommand) -> Void

    @State private var lastLocation: CGPoint? = nil

    var body: some View {
        ZStack {
            Color(.systemGray6)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                Image(systemName: "hand.point.up.left.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(.tint)
                Text("Modo Trackpad Activo")
                    .font(.headline)
                Text("Desliza un dedo para mover el cursor.\nToca para hacer clic.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let current = value.location
                    if let last = lastLocation {
                        let dx = current.x - last.x
                        let dy = current.y - last.y
                        if abs(dx) > 0.5 || abs(dy) > 0.5 {
                            onCommand(.move(dx: Double(dx), dy: Double(dy)))
                        }
                    }
                    lastLocation = current
                }
                .onEnded { value in
                    let distance = hypot(value.translation.width, value.translation.height)
                    lastLocation = nil
                    
                    // Si el desplazamiento fue menor a 5 puntos, es un tap (click)
                    if distance < 5.0 {
                        onCommand(.down(button: .left))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            onCommand(.up(button: .left))
                        }
                    }
                }
        )
    }
}
