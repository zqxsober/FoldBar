import Foundation

enum PanelPositioner {
    static func calculateOrigin(
        anchorRect: CGRect,
        panelSize: CGSize,
        visibleFrame: CGRect,
        verticalGap: CGFloat = 6,
        screenPadding: CGFloat = 8
    ) -> CGPoint {
        let minX = visibleFrame.minX + screenPadding
        let minY = visibleFrame.minY + screenPadding
        let maxX = max(minX, visibleFrame.maxX - panelSize.width - screenPadding)
        let maxY = max(minY, visibleFrame.maxY - panelSize.height - screenPadding)

        return CGPoint(
            x: min(max(anchorRect.midX - panelSize.width / 2, minX), maxX),
            y: min(max(anchorRect.minY - verticalGap - panelSize.height, minY), maxY)
        )
    }
}
