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
        .modifier(PageTransform(tall: drawerWidth != nil))
        // Center the fixed-width content outside the replaceable subtree.
        // A per-tab frame can retain a stale leading offset on the next open.
        .modifier(WorkspaceDrawerLayout(width: drawerWidth))
    }
}

/// The opening transition supplies visibility and the shell spring supplies
/// height progress. Combine both at the same top anchor, inside the clip.
/// A height change must never retain a second, outgoing page.
private struct PageTransform: AnimatableModifier {
    @Environment(\.notchPageProgress) private var visibility
    let destination: CGFloat
    var animatableData: CGFloat

    init(tall: Bool) {
        destination = tall ? 1 : 0
        animatableData = destination
    }

    func body(content: Content) -> some View {
        // Clamp overshoot so the new page never pulses after the spring crosses its target.
        let remaining = min(1, max(0, destination == 1 ? 1 - animatableData : animatableData))
        let progress = min(1, max(0, visibility))
        let scale = NotchMotion.initialPageScale + (1 - NotchMotion.initialPageScale) * progress * (1 - remaining)
        // These are already presentation values. Disable interpolation just on
        // the two effects, preserving animations inside the live page.
        content.animation(nil) { page in
            page.scaleEffect(scale, anchor: .top)
                .opacity(1 - 0.6 * remaining)
        }
    }
}
