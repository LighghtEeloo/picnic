import SwiftUI

struct Inspector: View {
    let image: CGImage?
    @State private var zoom = 1.0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack {
            HStack {
                Text("检查小字").font(.headline)
                Spacer()
                Text("缩放").foregroundStyle(Color.muted)
                Slider(value: $zoom, in: 0.5...2.5, step: 0.25).frame(width: 150)
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let image {
                ScrollView([.vertical, .horizontal]) {
                    Image(decorative: image, scale: 1).resizable()
                        .frame(width: CGFloat(image.width)*zoom, height: CGFloat(image.height)*zoom)
                }.background(Color.desk)
            }
        }.padding(18).frame(width: 860, height: 550)
    }
}
