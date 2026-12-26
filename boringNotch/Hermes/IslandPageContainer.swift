import SwiftUI

/// Change the page immediately while the surrounding notch keeps animating its size.
/// A transition on the outer opened body does not cover conditional views inside it:
/// without this boundary SwiftUI retains the outgoing page for an implicit crossfade.
struct IslandPageContainer<Selection: Hashable, Content: View>: View {
    let selection: Selection
    let drawerWidth: CGFloat?
    @ViewBuilder var content: (Selection) -> Content

    var body: some View {
        ZStack(alignment: .topLeading) {
            content(selection)
                .id(selection)
                .transition(.identity)
        }
        // Give each selection the same horizontal track, even when the previous
        // page's intrinsic width was smaller than the available notch width.
        .frame(maxWidth: .infinity, alignment: .top)
        .transaction(value: drawerWidth) { $0.animation = nil }
        .transaction(value: selection) { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        // Center the fixed-width content outside the replaceable subtree.
        // A per-tab frame can retain a stale leading offset on the next open.
        .modifier(WorkspaceDrawerLayout(width: drawerWidth))
    }
}
