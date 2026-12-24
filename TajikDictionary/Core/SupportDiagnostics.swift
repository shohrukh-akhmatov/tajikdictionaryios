import CFNetwork
import Darwin
import SwiftUI
import UIKit

struct SupportEmailPayload: Identifiable {
    let id = UUID()
    let subject: String
    let initialNote: String
    let diagnostics: String
}

enum SupportDiagnostics {
    static let supportEmail = "shohlabs.dev@gmail.com"

    @MainActor static func buildSummary(extraContext: [(String, String)] = []) -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        let bundleId = Bundle.main.bundleIdentifier ?? "tj.tajikdictionary"
        let (networkLabel, vpnLabel) = readNetworkAndVpn()

        var lines = [
            "App: \(version) (\(build)) [\(bundleId)]",
            "OS: iOS \(UIDevice.current.systemVersion)",
            "Device: \(deviceIdentifier())",
            "System locale: \(Locale.current.identifier)",
            "Network: \(networkLabel)",
            "VPN: \(vpnLabel)",
        ]
        for (key, value) in extraContext where !value.isEmpty {
            lines.append("\(key): \(value)")
        }
        return lines.joined(separator: "\n")
    }

    static func buildEmailBody(initialNote: String, diagnostics: String) -> String {
        let header = initialNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if header.isEmpty {
            return "\n\n--- Diagnostics ---\n\(diagnostics)"
        }
        return "\(header)\n\n--- Diagnostics ---\n\(diagnostics)"
    }

    static func mailURL(subject: String, body: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = supportEmail
        comps.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: body),
        ]
        return comps.url
    }

    @MainActor private static func deviceIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machine = withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
        return machine.isEmpty ? UIDevice.current.model : machine
    }

    private static func readNetworkAndVpn() -> (network: String, vpn: String) {
        let vpnActive = isVpnActive()
        let network = activeInterfaceKind()
        return (network, vpnActive ? "Active" : "Inactive")
    }

    private static func isVpnActive() -> Bool {
        guard let proxySettings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
              let scoped = proxySettings["__SCOPED__"] as? [String: Any]
        else {
            return false
        }
        let vpnPrefixes = ["tap", "tun", "ppp", "ipsec", "utun"]
        return scoped.keys.contains { key in
            let lower = key.lowercased()
            return vpnPrefixes.contains { lower.hasPrefix($0) }
        }
    }

    private static func activeInterfaceKind() -> String {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return "Unknown"
        }
        defer { freeifaddrs(ifaddr) }

        var hasWifi = false
        var hasCellular = false
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let namePtr = current.pointee.ifa_name {
                let name = String(cString: namePtr)
                if name.hasPrefix("en") {
                    hasWifi = true
                } else if name.hasPrefix("pdp_ip") {
                    hasCellular = true
                }
            }
            ptr = current.pointee.ifa_next
        }
        if hasWifi { return "Wi-Fi" }
        if hasCellular { return "Cellular" }
        return "Offline"
    }
}

struct SupportFeedbackSheet: View {
    let payload: SupportEmailPayload
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(AppLanguage.localized("To help diagnose issues (such as network or VPN problems), your email will include the following device and app info:"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                ScrollView {
                    Text(payload.diagnostics)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(12)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Spacer()
            }
            .padding()
            .navigationTitle(AppLanguage.localized("Send support email"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLanguage.localized("Open Email")) {
                        let body = SupportDiagnostics.buildEmailBody(
                            initialNote: payload.initialNote,
                            diagnostics: payload.diagnostics
                        )
                        if let url = SupportDiagnostics.mailURL(subject: payload.subject, body: body) {
                            openURL(url)
                        }
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
