import SwiftUI

extension Color {
    init(rgb: Int) {
        self.init(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }

    static let ink = Color(rgb: 0x173735)
    static let pine = Color(rgb: 0x126B58)
    static let muted = Color(rgb: 0x526966)
    static let mint = Color(rgb: 0xDFF3EB)
    static let paper = Color(rgb: 0xF6F8F6)
}

// One small vector landscape, shared by the window artwork and the app icon.
struct Landscape: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: w*x, y: h*y) }
            func layer(_ coordinates: [(CGFloat, CGFloat)], _ color: Int) {
                var path = Path()
                path.move(to: point(0, 1))
                for p in coordinates { path.addLine(to: point(p.0, p.1)) }
                path.addLine(to: point(1, 1))
                path.closeSubpath()
                context.fill(path, with: .color(Color(rgb: color)))
            }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [Color(rgb: 0xF99574), Color(rgb: 0xFFD394), Color(rgb: 0xFFE7B3)]),
                startPoint: .zero, endPoint: point(0, 0.66)))
            let sun = min(w, h) * 0.35
            context.fill(Path(ellipseIn: CGRect(x: w*0.62-sun/2, y: h*0.36-sun/2, width: sun, height: sun)),
                         with: .color(Color(rgb: 0xFFF4CC)))
            layer([(0,0.52),(0.15,0.35),(0.31,0.48),(0.48,0.30),(0.63,0.48),(0.78,0.39),(1,0.51)],0xE08060)
            layer([(0,0.57),(0.28,0.41),(0.49,0.60),(0.66,0.51),(0.89,0.34),(1,0.41)],0x408B80)
            layer([(0,0.61),(1,0.61)],0x80C7B0)
            for j in 0..<7 {
                let x = 0.42 + 0.06 * sin(Double(j)*3.4)
                let r = CGRect(x: w*x, y: h*(0.625 + Double(j)*0.039), width: w*(0.34 - Double(j)*0.025), height: h*0.012)
                context.fill(Path(roundedRect: r, cornerRadius: h*0.01), with: .color(.white.opacity(0.66)))
            }
            layer([(0,0.38),(0.14,0.52),(0.46,0.67),(0,0.7),(0,1),(0.64,1),(1,0.72)],0x1F695F)
            layer([(0,0.73),(0.17,0.76),(0.49,0.92),(0.65,0.82),(1,0.7)],0x104B48)
            for (x, y, scale) in [(0.03,0.79,0.26),(0.14,0.82,0.4),(0.25,0.87,0.23),(0.91,0.78,0.34),(0.8,0.84,0.24)] {
                for i in 0..<3 {
                    var tree = Path()
                    let dx = scale*(0.11 + Double(i)*0.04)
                    let top = y - scale + Double(i)*scale*0.24
                    tree.move(to: point(x, top))
                    tree.addLine(to: point(x-dx, top+scale*0.51))
                    tree.addLine(to: point(x+dx, top+scale*0.51))
                    context.fill(tree, with: .color(Color(rgb: 0x104B48)))
                }
            }
        }
    }
}

struct TransferArt: View {
    var body: some View {
        ZStack {
            Circle().fill(.white.opacity(0.47)).frame(width: 143)
            Landscape()
                .clipShape(RoundedRectangle(cornerRadius: 11))
                .overlay(alignment: .top) { Capsule().fill(Color.ink).frame(width: 22, height: 5).padding(.top, 4) }
                .frame(width: 62, height: 122).padding(4)
                .background(Color.ink, in: RoundedRectangle(cornerRadius: 15))
                .overlay(RoundedRectangle(cornerRadius: 15).stroke(.white.opacity(0.65), lineWidth: 1))
                .shadow(color: .ink.opacity(0.2), radius: 6, y: 5)
                .rotationEffect(.degrees(-12)).offset(x: -40, y: -3)
            Landscape()
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .frame(width: 92, height: 79).padding(6).padding(.bottom, 10)
                .background(.white, in: RoundedRectangle(cornerRadius: 10))
                .shadow(color: .ink.opacity(0.23), radius: 7, y: 5)
                .rotationEffect(.degrees(10)).offset(x: 28, y: 9)
            Image(systemName: "arrow.down")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white).frame(width: 36, height: 36)
                .background(Color.pine, in: Circle()).overlay(Circle().stroke(.white, lineWidth: 3))
                .offset(x: 61, y: 48)
        }.frame(width: 180, height: 150)
        .accessibilityHidden(true)
    }
}
