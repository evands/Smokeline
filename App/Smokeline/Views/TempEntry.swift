import GrillKit
import SwiftUI

/// A large number with − and + beside it.
struct BigStepper: View {
    /// The value in °F.
    @Binding var value: Int
    let range: ClosedRange<Int>
    /// Step in °F.
    let step: Int
    let celsius: Bool

    var body: some View {
        HStack(spacing: 24) {
            button("minus", by: -step)
            Text(Temperature.text(value, celsius: celsius))
                .font(.system(size: 64, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .frame(minWidth: 150)
            button("plus", by: step)
        }
    }

    private func button(_ symbol: String, by delta: Int) -> some View {
        Button {
            let next = min(max(value + delta, range.lowerBound), range.upperBound)
            if next == value {
                Haptics.limit()
            } else {
                Haptics.step()
            }
            withAnimation(.snappy) { value = next }
        } label: {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .frame(width: 52, height: 52)
                .background(Theme.card, in: Circle())
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(delta < 0 ? "Lower" : "Higher")
    }
}

/// A row of tappable values.
struct ChipRow<Item: Hashable>: View {
    let items: [Item]
    let title: (Item) -> String
    let isSelected: (Item) -> Bool
    let select: (Item) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.self) { item in
                    Button {
                        if !isSelected(item) { Haptics.step() }
                        select(item)
                    } label: {
                        Text(title(item))
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .foregroundStyle(isSelected(item) ? Color.black : Color.primary)
                            .background(isSelected(item) ? AnyShapeStyle(Theme.ember) : AnyShapeStyle(Theme.card),
                                        in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }
}
