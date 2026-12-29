import Campfire
import SwiftUI

struct JoinView: View {
    @Bindable var seat: PlayerSeat
    @State private var picked: String?
    @State private var code = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Your name") {
                    TextField("Name", text: $seat.name)
                }
                Section("Tables nearby") {
                    if seat.rooms.isEmpty {
                        Text("Looking for a host on this Wi-Fi…").foregroundStyle(.secondary)
                    }
                    ForEach(seat.rooms, id: \.self) { name in
                        Button { picked = name } label: {
                            HStack {
                                Text(name)
                                Spacer()
                                if picked == name { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
                Section("Room code") {
                    TextField("6 letters and numbers", text: $code)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                }
                if let notice = seat.notice {
                    Text(notice).foregroundStyle(.red)
                }
                Button(picked == nil && seat.canJoinFromAnywhere ? "Join from anywhere" : "Join") {
                    seat.join(Room(name: picked ?? "", code: code))
                }
                .disabled((picked == nil && !seat.canJoinFromAnywhere) || !Room.isValid(code) || seat.name.isEmpty)
            }
            .navigationTitle("21")
        }
    }
}

struct TableView: View {
    @Bindable var seat: PlayerSeat

    var body: some View {
        VStack(spacing: 18) {
            LinkBar(link: seat.link, room: seat.room?.name ?? "", leave: seat.leave)
            if let state = seat.state {
                DealerHand(state: state)
                MyHand(state: state, me: seat.me)
                Others(state: state, myID: seat.me?.id)
            }
            Spacer(minLength: 0)
            if seat.state?.phase == .done {
                Text("Hand over. Next deal coming up…").foregroundStyle(.white.opacity(0.8))
            }
            if let notice = seat.notice {
                Text(notice).foregroundStyle(.yellow)
            }
            HStack(spacing: 16) {
                Button("Hit", action: seat.hit).buttonStyle(.borderedProminent)
                Button("Stand", action: seat.stand).buttonStyle(.bordered).tint(.white)
            }
            .controlSize(.large)
            .disabled(!seat.canPlay || seat.autoPlay)
            Toggle("Auto-play", isOn: $seat.autoPlay)
                .foregroundStyle(.white)
                .fixedSize()
        }
        .padding()
        .background(Color.felt)
    }
}

private struct LinkBar: View {
    let link: GamePlayer<TwentyOne>.Link
    let room: String
    let leave: () -> Void

    var body: some View {
        HStack {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(label).font(.subheadline)
            Spacer()
            Button("Leave", action: leave).tint(.white)
        }
        .foregroundStyle(.white)
    }

    private var color: Color {
        switch link {
        case .online: .green
        case .connecting: .yellow
        case .offline, .refused: .red
        }
    }

    private var label: String {
        switch link {
        case .online: room.isEmpty ? "Connected" : room
        case .connecting: "Connecting to \(room)…"
        case .offline: "Offline"
        case let .refused(why): why
        }
    }
}

private struct MyHand: View {
    let state: TwentyOne.State
    let me: TwentyOne.Seat?

    var body: some View {
        if let me, me.inRound {
            HandView(title: "You", cards: me.hand, note: TwentyOne.status(of: me, in: state))
                .padding(12)
                .background(.black.opacity(0.2), in: .rect(cornerRadius: 10))
        } else {
            Text(state.phase == .playing ? "You're in the next hand." : "Waiting for the dealer…")
                .foregroundStyle(.white.opacity(0.8))
        }
    }
}

private struct Others: View {
    let state: TwentyOne.State
    let myID: String?

    var body: some View {
        ForEach(state.seats.filter { $0.id != myID && $0.inRound }) { other in
            HStack {
                Text(other.name)
                Spacer()
                Text(other.hand.map { $0.label + $0.symbol }.joined(separator: " "))
                Text(TwentyOne.totalLabel(other.hand)).monospacedDigit().bold()
                Text(TwentyOne.status(of: other, in: state) ?? "")
                    .foregroundStyle(.yellow).bold()
                    .frame(width: 58, alignment: .trailing)
            }
            .font(.subheadline)
            .foregroundStyle(.white)
        }
    }
}
