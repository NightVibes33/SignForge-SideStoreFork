//
//  CompactPillLayout.swift
//  SideStore
//

import Foundation

/// Geometry used by the actual compact PillButton. A navigation transition can
/// temporarily provide zero-size bounds before the bar is fully laid out.
struct CompactPillLayout {
    let width: CGFloat
    let cornerRadius: CGFloat
    let trackHeight: CGFloat
    let progressScale: CGFloat

    init(size: CGSize, trackHeight measured: CGFloat, preferredTrackHeight: CGFloat) {
        let width = size.width.isFinite ? max(0, size.width) : 0
        let height = size.height.isFinite ? max(0, size.height) : 0
        self.width = width
        self.cornerRadius = min(width, height) / 2

        // Never divide by a zero-sized UIProgressView during compact collapse.
        if measured.isFinite, measured > 0 {
            self.trackHeight = measured
        } else {
            self.trackHeight = preferredTrackHeight.isFinite ? max(preferredTrackHeight, 1) : 1
        }
        let scale = height > 0 ? height / self.trackHeight : 1
        self.progressScale = scale.isFinite && scale > 0 ? scale : 1
    }
}
