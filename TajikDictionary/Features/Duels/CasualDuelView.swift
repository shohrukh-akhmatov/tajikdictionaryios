import SwiftUI

private struct PlayReply: Decodable {
    struct Failure: Decodable { let message: String }
    struct Deletion: Decodable { let status: String }
    let result: CasualDuelRoom?
    let error: Failure?
}

private struct PlayFailure: Error {
    let code: String
    init(_ code: String) { self.code = code }
}

// A separate credential per local profile. Never mounts the ranked or private-link identity.
@MainActor private final class GuestDuelSession {
    let key: String
    private let generation = UUID()
    private let auth = FirebaseAuthSession()

    init(profile: String) { key = "casual-v2." + profile }
    var guest: StoredFirebaseAccount? { FirebaseKeychainStore.load(profileId: key) }

    func send(_ action: String, version: String, room: CasualDuelRoom?, input: String) async throws -> CasualDuelRoom? {
        let start = ["quick", "invite", "join"].contains(action)
        guard let check = await FirebaseAppCheckTokenBox.shared.refreshToken() else { throw PlayFailure("APP_CHECK") }
        if guest == nil && start {
            guard let signup = await FirebaseAuthSession.signUpAnonymousExplicit(appCheck: check) else {
                throw PlayFailure("AUTH")
            }
            let proof = (UUID().uuidString + UUID().uuidString).lowercased().replacingOccurrences(of: "-", with: "")
            let created = StoredFirebaseAccount(uid: signup.uid, refreshToken: signup.refreshToken,
                ownerEpoch: nil, alias: nil, registeredInstallID: proof)
            guard guest == nil, FirebaseKeychainStore.save(created, profileId: key) else { throw PlayFailure("AUTH") }
        }
        guard let account = guest, let proof = account.registeredInstallID else { throw PlayFailure("AUTH") }
        let key = self.key
        let admission = FirebaseCallableAdmission(
            binding: .init(projectID: FirebaseProjectConfig.approvedProjectID, uid: account.uid, generation: generation),
            refreshToken: account.refreshToken,
            isCurrent: { FirebaseKeychainStore.load(profileId: key)?.uid == account.uid },
            persistRefreshToken: { next in
                guard var current = FirebaseKeychainStore.load(profileId: key),
                      current.uid == account.uid, current.refreshToken == account.refreshToken else { return false }
                current.refreshToken = next
                return FirebaseKeychainStore.save(current, profileId: key)
            }, appCheckToken: { check })
        guard let token = await auth.validSession(admission: admission), admission.isCurrent() else {
            throw PlayFailure("AUTH")
        }
        var data: [String: Any] = ["action": action, "version": version, "proof": proof]
        if start || action == "move" { data["op"] = UUID().uuidString.lowercased() }
        if start {
            data["consent"] = true
            if action == "join" { data["code"] = input }
        } else if action != "delete" {
            guard let room else { throw PlayFailure("ROOM_UNAVAILABLE") }
            data["room"] = room.room
            if action == "move" {
                data["seq"] = room.seq
                data["word"] = input
            }
        }
        var request = URLRequest(url: URL(string: FirebaseProjectConfig.approvedCallableOrigin + "/duelPlay")!,
                                 timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + token.idToken, forHTTPHeaderField: "Authorization")
        request.setValue(check, forHTTPHeaderField: "X-Firebase-AppCheck")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["data": data])
        let bytes = try await FirebaseHTTPTransport.callablePayload(for: request)
        guard admission.isCurrent() else { throw PlayFailure("AUTH") }
        if action == "delete" {
            struct Receipt: Decodable { let result: PlayReply.Deletion? }
            if try JSONDecoder().decode(Receipt.self, from: bytes).result?.status == "deleted" {
                FirebaseKeychainStore.delete(profileId: key)
                return nil
            }
        }
        let reply = try JSONDecoder().decode(PlayReply.self, from: bytes)
        guard let result = reply.result, result.isValid else { throw PlayFailure(reply.error?.message ?? "CONNECTION") }
        return result
    }
}

struct CasualDuelView: View {
    let engine: DuelWordEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var session: GuestDuelSession
    @State private var room: CasualDuelRoom?
    @State private var received = ProcessInfo.processInfo.systemUptime
    @State private var code = ""
    @State private var word = ""
    @State private var message = ""
    @State private var busy = false
    @State private var polling = false
    @State private var disconnected = false
    @State private var confirmDelete = false
    @State private var confirmReport = false
    @State private var hasGuest: Bool

    init(profile: String, engine: DuelWordEngine) {
        let session = GuestDuelSession(profile: profile)
        self.engine = engine
        _session = State(initialValue: session)
        _hasGuest = State(initialValue: session.guest != nil)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let room { match(room) } else { lobby }
                    if busy { ProgressView() }
                    if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.secondary) }
                    if disconnected, room?.live == true { Button("Reconnect") { send("state") } }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(busy)
                .padding()
                .frame(maxWidth: 560)
            }
            .navigationTitle("Online Duels")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(busy || room?.live == true && !disconnected)
                }
            }
            .alert("Delete your online guest profile?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) { send("delete") }
                Button("Cancel", role: .cancel) {}
            } message: { Text("This removes your guest account and blocked players. Local practice stays on this device.") }
            .confirmationDialog("Report and block this player?", isPresented: $confirmReport) {
                Button("Report and block", role: .destructive) { send("report") }
            } message: { Text("This ends the duel and prevents future matches with this guest.") }
        }
        .interactiveDismissDisabled()
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                if room?.live == true && !busy && !disconnected {
                    polling = true
                    await perform("state")
                    polling = false
                }
                try? await Task.sleep(for: .milliseconds(room?.status == "waiting" ? 1800 : 1000))
            }
        }
    }

    @ViewBuilder private var lobby: some View {
        Image(systemName: "globe").font(.largeTitle).foregroundStyle(.tint)
        Text("English word chain").font(.title2.bold())
        Text("Each player has 30 seconds total. Start with the letter shown and play a new word each turn.")
        Text("By starting or joining, you agree to an anonymous online profile. Your opponent sees approved words only.")
            .foregroundStyle(.secondary).font(.callout)
        Button { send("quick") } label: { Label("Quick Match", systemImage: "bolt.fill").frame(maxWidth: .infinity) }
        Divider()
        Button("Create private code") { send("invite") }.buttonStyle(.bordered)
        HStack {
            TextField("8-character code", text: $code)
                .textInputAutocapitalization(.characters).autocorrectionDisabled().textFieldStyle(.roundedBorder)
            Button("Join") { send("join") }.disabled(cleanCode.count != 8)
        }
        if hasGuest {
            Button("Delete online guest profile", role: .destructive) { confirmDelete = true }.buttonStyle(.plain)
        }
    }

    private var cleanCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }

    @ViewBuilder private func match(_ r: CasualDuelRoom) -> some View {
        switch r.status {
        case "waiting":
            ProgressView()
            if r.code.isEmpty { Text("Finding a player…").font(.title2.bold()) }
            else {
                Text("Share this private code")
                Text(r.code).font(.largeTitle.monospaced().bold()).textSelection(.enabled)
                ShareLink(item: r.code) { Label("Share code", systemImage: "square.and.arrow.up") }
            }
        case "ready":
            Text(r.ready ? "Waiting for your opponent…" : "Opponent found").font(.title2.bold())
            if !r.ready { Button("Ready") { send("ready") } }
        case "active":
            Text(r.mine ? "Your turn" : "Opponent’s turn").font(.headline)
            Text(r.letter.uppercased()).font(.system(size: 70, weight: .bold)).foregroundStyle(.tint)
        case "finished":
            Text(r.won ? "You won" : "You lost").font(.largeTitle.bold())
            Text(r.reason == "timeout" ? "Time ran out" : "A player resigned")
        default:
            Text("No match this time").font(.title2.bold())
        }
        if r.live {
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                let elapsed = Int((ProcessInfo.processInfo.systemUptime - received) * 1000)
                if r.status == "active" {
                    HStack {
                        Text("You \(seconds(r.myMs - (r.mine ? elapsed : 0)))s")
                        Spacer()
                        Text("Opponent \(seconds(r.theirMs - (r.mine ? 0 : elapsed)))s")
                    }.font(.headline.monospacedDigit())
                } else { Text("\(seconds(r.remaining - elapsed))s remaining").monospacedDigit() }
            }
        }
        if r.status == "active" {
            HStack {
                TextField("English word", text: $word).autocorrectionDisabled()
                    .textInputAutocapitalization(.never).textFieldStyle(.roundedBorder)
                    .submitLabel(.send).onSubmit { send("move") }
                Button("Play") { send("move") }.disabled(word.isEmpty)
            }.disabled(!r.mine || disconnected)
        }
        if !r.words.isEmpty {
            Text(r.words.reversed().joined(separator: "  ←  ")).font(.title3).textSelection(.enabled)
        }
        if r.live {
            Button(r.status == "active" ? "Resign" : "Cancel", role: .destructive) { send("leave") }.buttonStyle(.bordered)
        } else {
            Button("Back to lobby") { room = nil; message = ""; word = ""; code = "" }
        }
        if ["ready","active","finished"].contains(r.status) {
            Button("Report and block") { confirmReport = true }.buttonStyle(.plain).font(.footnote)
        }
    }

    private func seconds(_ ms: Int) -> Int { max(0, ms + 999) / 1000 }

    private func send(_ action: String) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            while polling { try? await Task.sleep(for: .milliseconds(40)) }
            await perform(action)
        }
    }

    private func perform(_ action: String) async {
        let input = action == "join" ? cleanCode : word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if action == "move", room?.permits(input, engine: engine) != true {
            message = "Use a new dictionary word starting with the letter shown."
            return
        }
        do {
            let updated = try await session.send(action, version: engine.lexiconVersion, room: room, input: input)
            if Task.isCancelled { return }
            if action != "state" || updated?.seq != room?.seq || disconnected || updated?.status != room?.status {
                message = ""
            }
            disconnected = false
            received = ProcessInfo.processInfo.systemUptime
            room = updated
            if action == "move", updated?.issue == "" { word = "" }
            if action == "delete" { message = "Online guest profile deleted." }
            switch updated?.issue {
            case "REPORTED": message = "Player reported and blocked."
            case "", nil: break
            default: message = "Move declined. Check the current letter and try another word."
            }
        } catch {
            if Task.isCancelled { return }
            disconnected = room?.live == true
            switch (error as? PlayFailure)?.code {
            case "BAD_CODE", "INVITE_UNAVAILABLE": message = "That code is invalid, expired, or already used."
            case "SLOW_DOWN": message = "Too many attempts. Try again in a minute."
            case "UPDATE_REQUIRED": message = "Update the app to play online."
            case "APP_CHECK": message = "Couldn’t verify this app. Check your connection and try again."
            case "ROOM_UNAVAILABLE": room = nil; disconnected = false; message = "This match has expired."
            default: message = "Couldn’t connect to Online Duels. Please try again."
            }
        }
        hasGuest = session.guest != nil
    }
}
