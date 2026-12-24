//
//  Sensores_Iphone_MacApp.swift
//  Sensores Iphone Mac
//
//  Created by Daniel Ruiz on 24/12/26.
//

import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private weak var mainWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(windowDidBecomeKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
        nc.addObserver(self, selector: #selector(windowDidMiniaturize(_:)), name: NSWindow.didMiniaturizeNotification, object: nil)
        nc.addObserver(self, selector: #selector(windowDidDeminiaturize(_:)), name: NSWindow.didDeminiaturizeNotification, object: nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func isMainWindow(_ win: NSWindow) -> Bool {
        win.contentViewController != nil &&
        !win.title.hasPrefix("Cámara") &&
        win.title != "Captura" &&
        !(win is NSPanel)
    }

    @objc internal func windowDidBecomeKey(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, isMainWindow(win) else { return }
        mainWindow = win
        win.delegate = self
        hideToMenuBar(false)
    }

    @objc internal func windowDidMiniaturize(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, isMainWindow(win) else { return }
        mainWindow = win
        hideToMenuBar(true)
    }

    @objc internal func windowDidDeminiaturize(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, isMainWindow(win) else { return }
        mainWindow = win
        hideToMenuBar(false)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === mainWindow || isMainWindow(sender) else { return true }
        mainWindow = sender
        sender.orderOut(nil)
        hideToMenuBar(true)
        return false
    }

    private func hideToMenuBar(_ hide: Bool) {
        if hide {
            showStatusItem()
            NSApp.setActivationPolicy(.accessory)
        } else {
            hideStatusItem()
            NSApp.setActivationPolicy(.regular)
        }
    }

    private func showStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "iphone.radiowaves.left.and.right", accessibilityDescription: "Sensores iPhone")
        let menu = NSMenu()
        menu.addItem(withTitle: "Mostrar ventana", action: #selector(showMainWindow), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Salir", action: #selector(quitApp), keyEquivalent: "q")
        menu.items.forEach { $0.target = self }
        item.menu = menu
        statusItem = item
    }

    private func hideStatusItem() {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
    }

    @objc private func showMainWindow() {
        hideToMenuBar(false)
        NSApp.activate(ignoringOtherApps: true)
        if let win = mainWindow ?? NSApp.windows.first(where: { isMainWindow($0) }) {
            win.deminiaturize(nil)
            win.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

@main
struct Sensores_Iphone_MacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup("Sensores iPhone Mac", id: "main") {
            ContentView()
        }
    }
}
