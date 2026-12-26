import SwiftUI

/// Only the clip and the footer follow the spring. Give the lazy list its final
/// viewport once, subtracting the actual space taken by search, chips and input.
struct DrawerScrollViewport: ViewModifier {
    static let space = "island.drawer"
    let drawerHeight: CGFloat

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            let currentHeight = proxy.bounds(of: .named(Self.space))?.height ?? drawerHeight
            let controls = max(0, currentHeight - proxy.size.height)
            let height = max(1, drawerHeight - controls)
            content
                .frame(height: height, alignment: .top)
                .transaction(value: height) { $0.animation = nil }
        }
        .clipped()
    }
}
