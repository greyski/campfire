import SwiftUI

struct HostView: View {
    @Bindable var table: HostTable

    var body: some View {
        VStack(spacing: 16) {
            RoomBanner(name: table.room.name, code: table.room.code,
                       status: [table.listening, table.relayStatus].compactMap { $0 }.joined(separator: " · "))
            DealerHand(state: table.state)
            Divider().overlay(.white.opacity(0.3))
            SeatList(state: table.state, connected: table.connected)
            Spacer(minLength: 0)
            HStack(spacing: 20) {
                Button(table.state.phase == .done ? "Next Round" : "Deal") { table.deal() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
                    .disabled(!table.canDeal)
                Toggle("Auto-deal", isOn: $table.autoDeal)
                    .foregroundStyle(.white)
            }
        }
        .padding(24)
        .background(Color.felt)
    }
}

private struct RoomBanner: View {
    let name: String
    let code: String
    let status: String

    var body: some View {
        VStack(spacing: 4) {
            Text(name).font(.title2.bold())
            Text(code).font(.system(size: 44, weight: .heavy, design: .monospaced)).kerning(6)
            Text(status).font(.caption).opacity(0.8)
        }
        .foregroundStyle(.white)
    }
}

private struct SeatList: View {
    let state: TwentyOne.State
    let connected: Set<String>

    var body: some View {
        if state.seats.isEmpty {
            Text("Waiting for players to join…").foregroundStyle(.white.opacity(0.8))
        }
        ForEach(state.seats) { seat in
            HandView(title: (connected.contains(seat.id) ? "" : "⚠︎ ") + seat.name, cards: seat.hand,
                     note: TwentyOne.status(of: seat, in: state))
        }
    }
}
