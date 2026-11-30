import AppKit
import SwiftUI

@main
struct GeneratePrefillIcon {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let iconset = root.appendingPathComponent("Resources/Prefill.iconset")
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                let renderer = ImageRenderer(content: AgentAvatar(size: CGFloat(pixels)))
                renderer.scale = 1
                let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
                let data = bitmap.representation(using: .png, properties: [:])!
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                try data.write(to: iconset.appendingPathComponent(name))
                if pixels == 1024 { try data.write(to: root.appendingPathComponent("design/identity/prefill.png")) }
            }
        }
        let proof = VStack(alignment: .leading, spacing: 32) {
            HStack(spacing: 28) {
                AgentAvatar(size: 180)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Prefill").font(.system(size: 42, weight: .semibold))
                    Text("App + agent").font(.system(size: 16)).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack(alignment: .center, spacing: 32) {
                AgentAvatar(size: 64)
                AgentAvatar(size: 40)
                AgentAvatar(size: 28)
                AgentAvatar(size: 20)
                Spacer()
                Image(nsImage: PrefillIdentity.menuBarIcon(unread: false))
                Image(nsImage: PrefillIdentity.menuBarIcon(unread: true))
            }
        }
        .padding(40).frame(width: 640, height: 380)
        .background(Color.white).foregroundStyle(Color(red: 0.14, green: 0.20, blue: 0.35))
        let preview = ImageRenderer(content: proof)
        preview.scale = 2
        try NSBitmapImageRep(cgImage: preview.cgImage!).representation(using: .png, properties: [:])!
            .write(to: root.appendingPathComponent("design/identity/prefill-identity.png"))
    }
}
