import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

@MainActor
final class MercedesSignIn: ObservableObject {
    enum Step: String {
        case access = "completar el inicio de sesión"
        case garage = "cargar el garaje"

        func warning(_ error: Error) -> String {
            if let failure = error as? IdentityError { return failure.localizedDescription }
            if let problem = error as? AppError {
                switch problem {
                case .http(let code) where code == 401 || code == 403:
                    return tr("Mercedes-Benz denegó el acceso al garaje (HTTP %@).", code)
                case .http(let code):
                    return tr("No se pudo %@ (HTTP %@).", tr(rawValue), code)
                case .formatError:
                    return tr("No se pudo %@. La respuesta tiene un formato inesperado.", tr(rawValue))
                default:
                    return problem.localizedDescription
                }
            }
            if let networkError = error as? URLError {
                if networkError.code == .notConnectedToInternet { return tr("No se pudo %@. Comprueba tu conexión a internet.", tr(rawValue)) }
                return tr("No se pudo %@ por un error de red (%@).", tr(rawValue), networkError.errorCode)
            }
            return tr("No se pudo %@.", tr(rawValue))
        }
    }

    @Published private var phaseKey: String?
    var phase: String? { phaseKey.map(tr) }
    private var task: Task<Void, Never>?

    @Published private(set) var canRestore = false
    private let keychain: MercedesKeychain

    init(keychain: MercedesKeychain = MercedesKeychain()) {
        self.keychain = keychain
    }

    func saved(_ id: String) -> Bool? {
        try? keychain.accounts().contains(id)
    }

    @discardableResult
    func restore(in store: GarageStore) -> Task<Void, Never>? {
        guard task == nil, store.source == .empty else { return nil }
        let ids: [String]
        do {
            ids = try keychain.accounts()
            canRestore = !ids.isEmpty
        } catch {
            canRestore = true
            store.warning = error.localizedDescription
            return nil
        }
        guard !ids.isEmpty else { return nil }
        // Set the account order before starting the requests so network latency
        // cannot determine which account handles a shared vehicle.
        for id in ids { store.prepareAccount(id, restoreHistory: true) }
        phaseKey = "Recuperando tu garaje…"
        task = Task {
            defer { phaseKey = nil; task = nil }
            await withTaskGroup(of: Void.self) { group in
                for id in ids {
                    group.addTask { await self.recover(id, in: store) }
                }
            }
            if !Task.isCancelled, store.source == .empty, let failure = store.accounts.first?.failure {
                store.warning = failure
            }
        }
        return task
    }

    func recover(_ id: String, in store: GarageStore) async {
        guard let account = store.accounts.first(where: { $0.id == id }),
              !Task.isCancelled, !account.isConnecting else { return }
        if account.isConnected {
            await store.refresh(account: id)
            return
        }
        let item = keychain.forAccount(id)
        let saved: SavedSession
        do {
            guard let previous = try item.read() else {
                store.removeAccount(id)
                canRestore = !store.accounts.isEmpty
                return
            }
            saved = previous
        } catch {
            store.accountFailure(id, message: Step.access.warning(error))
            return
        }
        let credential = MercedesCredential(saved, session: MercedesService.privateSession(),
                                            log: account.log, keychain: item, preferences: store.defaults)
        do {
            try await connect(credential, sessionID: saved.sessionID, account: id, in: store)
        } catch IdentityError.expired {
            guard !Task.isCancelled else { return }
            do {
                try item.delete(sessionID: saved.sessionID)
                store.removeAccount(id)
                canRestore = !store.accounts.isEmpty
                store.warning = canRestore ? account.name + " · " + IdentityError.expired.localizedDescription
                                             : IdentityError.expired.localizedDescription
            } catch {
                store.accountFailure(id, message: Step.access.warning(error))
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled, store.accounts.first(where: { $0.id == id })?.failure == nil {
                store.accountFailure(id, message: Step.garage.warning(error))
            }
        }
    }

    private func connect(_ credential: MercedesCredential, sessionID: UUID, account: String, in store: GarageStore) async throws {
        try Task.checkCancellation()
        let cfg = try Connection(base: ECERegion.bff, consumption: "", events: ECERegion.events,
                                 country: Language.systemRegion ?? "ES", sessionID: sessionID,
                                 preferences: store.defaults, attributes: ECERegion.attributes,
                                 sessionData: { await credential.sessionData() },
                                 refreshAfterRejection: { try await credential.access(afterRejection: $0) }) {
            try await credential.access()
        }
        try await store.connect(cfg, account: account)
    }

    func signOut(in store: GarageStore, account: String = "Mercedes me") {
        do {
            try keychain.forAccount(account).delete()
            store.removeAccount(account)
            canRestore = !store.accounts.isEmpty
        } catch {
            store.warning = error.localizedDescription
        }
    }

    func closeFile(in store: GarageStore) {
        guard case .file = store.source else { return }
        store.signOut()
        restore(in: store)
    }

    func signIn(in store: GarageStore) {
        guard task == nil else { return }
        if case .file = store.source { return }
        #if canImport(AppKit)
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else {
            store.warning = IdentityError.browser.localizedDescription
            return
        }
        #endif
        phaseKey = "Esperando a Mercedes me…"
        let log = store.newAccessLog()
        let item = keychain.forAccount(UUID().uuidString)
        task = Task {
            defer { phaseKey = nil; task = nil }
            var step = Step.access
            do {
                #if canImport(AppKit)
                let browser = MercedesBrowser(window: window)
                #else
                let browser = MercedesBrowser()
                #endif
                let (request, code) = try await MercedesAuthRequest.authorize { request in
                    let id = log.start(.browser, request.browserRequest)
                    do {
                        let callback = try await browser.open(request)
                        let code = try request.code(from: callback)
                        log.update(id, tr("Retorno validado"))
                        return code
                    } catch {
                        log.update(id, error is CancellationError ? tr("Cancelada") : error.localizedDescription)
                        throw error
                    }
                }
                try Task.checkCancellation()
                phaseKey = "Completando el inicio de sesión…"
                let credential = try await request.exchange(code, session: MercedesService.privateSession(),
                                                              log: log, keychain: item, preferences: store.defaults)
                store.prepareAccount(item.account, log: log)
                canRestore = true
                step = .garage
                try Task.checkCancellation()
                phaseKey = "Cargando tu garaje…"
                try await connect(credential, sessionID: request.sessionID, account: item.account, in: store)
            } catch {
                if Task.isCancelled, step == .garage {
                    signOut(in: store, account: item.account)
                } else if !Task.isCancelled && !(error is CancellationError) {
                    store.warning = step.warning(error)
                }
            }
        }
    }

    func cancel() { task?.cancel() }
}
