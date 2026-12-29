import SwiftUI

struct CardView: View {
    let card: TwentyOne.Card

    var body: some View {
        VStack(spacing: 0) {
            Text(card.label).font(.system(size: 18, weight: .bold, design: .rounded))
            Text(card.symbol).font(.system(size: 18))
        }
        .foregroundStyle(card.isRed ? Color.red : Color.black)
        .frame(width: 44, height: 62)
        .background(.white, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.black.opacity(0.2)))
        .shadow(radius: 1, y: 1)
    }
}

struct CardBack: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color(red: 0.6, green: 0.1, blue: 0.15))
            .overlay(RoundedRectangle(cornerRadius: 6).inset(by: 4).stroke(.white.opacity(0.6), lineWidth: 1.5))
            .frame(width: 44, height: 62)
            .shadow(radius: 1, y: 1)
    }
}

/// The dealer's hand, as everyone at the table sees it.
struct DealerHand: View {
    let state: TwentyOne.State

    var body: some View {
        HandView(title: "Dealer", cards: state.dealer, faceDown: state.holeCard, note: TwentyOne.dealerStatus(state))
    }
}

struct HandView: View {
    let title: String
    let cards: [TwentyOne.Card]
    var faceDown = false
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if !cards.isEmpty { Text(TwentyOne.totalLabel(cards)).font(.headline.monospacedDigit()) }
                if let note { Text(note).font(.subheadline.bold()).foregroundStyle(.yellow) }
            }
            HStack(spacing: -12) {
                ForEach(Array(cards.enumerated()), id: \.offset) { _, card in CardView(card: card) }
                if faceDown { CardBack() }
            }
            .frame(minHeight: 62, alignment: .leading)
        }
        .foregroundStyle(.white)
    }
}

extension Color {
    static let felt = Color(red: 0.05, green: 0.36, blue: 0.2)
}
