//
//  Sensores_IphoneApp.swift
//  Sensores Iphone
//
//  Created by Daniel Ruiz on 24/12/26.
//

import SwiftUI

@main
struct Sensores_IphoneApp: App {
    @State private var showSplash = true

    var body: some Scene {
        WindowGroup {
            ZStack {
                ContentView()

                if showSplash {
                    SplashView()
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    withAnimation(.easeOut(duration: 0.35)) {
                        showSplash = false
                    }
                }
            }
        }
    }
}

private struct SplashView: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.04, green: 0.07, blue: 0.13), Color(red: 0.12, green: 0.23, blue: 0.54)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .font(.system(size: 72))
                    .foregroundStyle(.cyan)
                Text("Sensores iPhone")
                    .font(.title.bold())
                    .foregroundStyle(.white)
            }
        }
    }
}
