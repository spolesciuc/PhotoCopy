import SwiftUI
import AppKit

@main
struct IconBuilder {
    @MainActor static func main() throws {
        let view = ZStack {
            RoundedRectangle(cornerRadius: 184).fill(Color.white)
                .shadow(color: .black.opacity(0.22), radius: 15, y: 10)
            Landscape().clipShape(RoundedRectangle(cornerRadius: 148)).padding(40)
            Image(systemName: "arrow.down").font(.system(size: 160, weight: .bold))
                .foregroundStyle(Color.ink).frame(width: 296, height: 296)
                .background(.white, in: Circle()).offset(x: 190, y: 190)
        }.frame(width: 824, height: 824).frame(width: 1024, height: 1024)
        let renderer = ImageRenderer(content: view)
        let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    }
}
