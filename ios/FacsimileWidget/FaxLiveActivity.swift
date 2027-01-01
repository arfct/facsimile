import ActivityKit
import SwiftUI
import WidgetKit

/// A fax sending or printing, on the Lock Screen and in the Dynamic Island
/// (docs/plans/2026-12-20-live-activities.md). The app starts, updates and
/// ends it; this only draws it. Caps and monospaced, as the app's lines.
struct FaxLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FaxActivityAttributes.self) { context in
            FaxActivityLockScreen(attributes: context.attributes, state: context.state, stale: context.isStale)
                .activityBackgroundTint(Color.black.opacity(0.6))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let a = context.attributes
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    FaxActivityGlyph(kind: a.kind, phase: s.phase)
                        .font(.title2)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(FaxActivity.short(s.phase))
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(FaxActivityStyle.tint(s.phase))
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(FaxActivity.label(a.kind, s.phase))
                        .font(.body.monospaced().weight(.semibold))
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        let party = FaxActivity.party(a, s)
                        if !party.isEmpty {
                            Text(party).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(FaxActivity.shownStatus(s, stale: context.isStale))
                            .font(.caption.monospaced())
                            .lineLimit(2)
                        FaxActivitySteps(kind: a.kind, state: s)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                FaxActivityGlyph(kind: a.kind, phase: s.phase)
            } compactTrailing: {
                Text(FaxActivity.short(s.phase))
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(FaxActivityStyle.tint(s.phase))
            } minimal: {
                FaxActivityGlyph(kind: a.kind, phase: s.phase)
            }
            .keylineTint(FaxActivityStyle.tint(s.phase))
        }
    }
}
