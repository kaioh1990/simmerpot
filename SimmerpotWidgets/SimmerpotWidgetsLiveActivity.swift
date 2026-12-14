import ActivityKit
import SwiftUI
import WidgetKit

/// The Lock Screen / Dynamic Island countdown shown while the cooker is heating
/// with a timer. It counts down to the expected end, then switches to the
/// honest "Timer should have ended" text (via `staleDate` and `context.isStale`)
/// because we do not know what the cooker does when the timer ends.
struct SimmerpotLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SlowCookerActivityAttributes.self) { context in
            LockScreenView(context: context)
                .activityBackgroundTint(Color.clear)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.state.modeName)
                        .font(.headline)
                }
                DynamicIslandExpandedRegion(.center) {
                    if context.isStale {
                        Text("Timer should have ended")
                            .font(.callout.weight(.semibold))
                    } else {
                        Text(
                            timerInterval: context.state.timerStart...context.state.timerEnd,
                            countsDown: true
                        )
                        .font(.title2.monospacedDigit())
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.isStale {
                        Text("Check your cooker.")
                            .font(.footnote)
                    }
                }
            } compactLeading: {
                if context.isStale {
                    Image(systemName: "exclamationmark.circle")
                        .accessibilityLabel("Timer should have ended")
                } else {
                    Text(context.state.modeName)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            } compactTrailing: {
                if !context.isStale {
                    CountdownRing(state: context.state)
                }
            } minimal: {
                if context.isStale {
                    Image(systemName: "exclamationmark.circle")
                } else {
                    CountdownRing(state: context.state)
                }
            }
        }
    }
}

/// A shrinking ring for the smallest island sizes, where hours, minutes and
/// seconds would be too small to read.
private struct CountdownRing: View {
    let state: SlowCookerActivityAttributes.ContentState

    var body: some View {
        ProgressView(timerInterval: state.timerStart...state.timerEnd, countsDown: true) {
            Text(state.modeName)
        } currentValueLabel: {
            EmptyView()
        }
        .progressViewStyle(.circular)
        .frame(width: 22, height: 22)
        .accessibilityLabel("Until about \(state.timerEnd.formatted(date: .omitted, time: .shortened))")
    }
}

struct LockScreenView: View {
    let context: ActivityViewContext<SlowCookerActivityAttributes>

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(context.state.modeName)
                    .font(.headline)
                if !context.isStale {
                    Text("Until about \(context.state.timerEnd.formatted(date: .omitted, time: .shortened))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            if context.isStale {
                Text("Timer should have ended. Check your cooker.")
                    .font(.footnote.weight(.semibold))
            } else {
                Text(
                    timerInterval: context.state.timerStart...context.state.timerEnd,
                    countsDown: true
                )
                .font(.title2.monospacedDigit())
                // Timer text takes all the width it is offered.
                .multilineTextAlignment(.trailing)
            }
        }
        .padding()
        .accessibilityElement(children: .combine)
    }
}
