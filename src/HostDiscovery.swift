import AppKit
import Foundation

@MainActor
func desktopCandidates() -> [URL] {
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").compactMap(\.bundleURL)
    let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
    return running + [installed, URL(fileURLWithPath: "/Applications/ChatGPT.app"), URL(fileURLWithPath: "/Applications/Codex.app")].compactMap { $0 }
}

@MainActor
func discoverHost() throws -> HostInstallation {
    try discoverHost(in: desktopCandidates())
}

func discoverHost(in candidates: [URL]) throws -> HostInstallation {
    guard let host = candidates.lazy.compactMap(HostInstallation.at).first else {
        throw SwitcherError.message("Cannot find an OpenAI-signed Codex desktop app and bundled executable. Install the official desktop app before switching providers.")
    }
    return host
}
