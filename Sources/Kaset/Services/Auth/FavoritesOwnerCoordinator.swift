import Foundation
import os

// MARK: - FavoritesOwnerCoordinator

/// Coordinates durable favorites-owner identity resolution, content/favorites scopes,
/// and cross-owner migration across account switches and app launches.
@MainActor
final class FavoritesOwnerCoordinator {
    private struct FavoritesOwnerFinalization: Codable, Hashable {
        let sourceOwnerID: String
        let targetOwnerID: String
        let accountIDs: [String]

        init(sourceOwnerID: String, targetOwnerID: String, accountIDs: some Sequence<String>) {
            self.sourceOwnerID = sourceOwnerID
            self.targetOwnerID = targetOwnerID
            self.accountIDs = Array(Set(accountIDs)).sorted()
        }
    }

    private struct FavoritesOwnerState: Codable {
        var ownerIDsByAliasID: [String: String]
        var accountIDsByOwnerID: [String: [String]]
        var emailAliasIDs: [String]?
        var pendingFinalizations: [FavoritesOwnerFinalization]?
    }

    private struct AccountContentScope {
        enum ProvisionalKind {
            case initialUnresolved
            case ownerConflict
        }

        let id: String
        var durableScopeID: String?
        var provisionalKind: ProvisionalKind?
    }

    private static let favoritesOwnerStateKey = "favorites.ownerState"

    private let favoritesManager: FavoritesManager
    private let favoritesOwnerDefaults: UserDefaults?
    private let logger: Logger

    private var favoritesScopeByAccountID: [String: String] = [:]
    private var contentScopeByAccountID: [String: AccountContentScope] = [:]
    private var contentScopeGeneration: UInt64 = 0
    private var didDetectFavoritesOwnerConflict = false
    private var favoritesOwnerID: String?
    private var favoritesOwnerIDByAliasID: [String: String] = [:]
    private var favoritesAccountIDsByOwnerID: [String: Set<String>] = [:]
    private var favoritesEmailAliasIDs: Set<String> = []
    private var pendingFavoritesOwnerFinalizations: Set<FavoritesOwnerFinalization> = []
    /// Owner corroborated by an email alias in the current auth generation.
    private var verifiedFavoritesOwnerID: String?

    init(
        favoritesManager: FavoritesManager,
        favoritesOwnerDefaults: UserDefaults?,
        logger: Logger = DiagnosticsLogger.auth
    ) {
        self.favoritesManager = favoritesManager
        self.favoritesOwnerDefaults = favoritesOwnerDefaults
        self.logger = logger
    }

    func restoreAndResume() {
        self.restoreFavoritesOwnerIdentity()
        self.resumePendingFavoritesOwnerFinalizations()
    }

    func currentAccountScopeID(for account: UserAccount?) -> String? {
        guard let account else { return nil }
        return self.contentScopeByAccountID[account.id]?.id
    }

    func favoritesScopeID(for account: UserAccount?) -> String? {
        guard let account else { return nil }
        return self.favoritesScopeByAccountID[account.id]
    }

    func accountFetchRequiresBoundary(
        currentAccount: UserAccount?,
        nextAccount: UserAccount?,
        response: AccountsListResponse,
        authState: AuthService.State
    ) -> Bool {
        guard let currentAccount,
              let nextAccount,
              currentAccount.id == nextAccount.id,
              let currentScope = self.contentScopeByAccountID[currentAccount.id]
        else { return true }

        if currentScope.provisionalKind == .ownerConflict {
            return true
        }

        guard let authFingerprintID = Self.favoritesAuthFingerprintID(from: authState),
              let emailAliasID = Self.favoritesEmailAliasID(from: response.googleEmail),
              let authBoundOwnerID = self.favoritesOwnerIDByAliasID[authFingerprintID]
        else { return false }

        let emailOwnerID = self.favoritesOwnerIDByAliasID[emailAliasID]
        return self.favoritesOwnerHasEmailAlias(authBoundOwnerID)
            && emailOwnerID != authBoundOwnerID
    }

    func resetForBoundary() {
        self.favoritesScopeByAccountID = [:]
        self.contentScopeByAccountID = [:]
        self.verifiedFavoritesOwnerID = nil
        self.favoritesOwnerID = nil
        self.favoritesManager.setActiveAccountScopeID(nil)
    }

    func updateFavoritesScopes(
        from response: AccountsListResponse,
        authState: AuthService.State,
        accountIdentityGeneration: UInt64
    ) {
        self.didDetectFavoritesOwnerConflict = false
        if let ownerID = self.resolveFavoritesOwnerID(from: response, authState: authState) {
            var scopes: [String: String] = [:]
            for account in response.accounts {
                scopes[account.id] = FavoritesManager.accountScopeID(
                    ownerID: ownerID,
                    accountID: account.id
                )
            }
            self.favoritesScopeByAccountID = scopes
            for account in response.accounts {
                if let scopeID = scopes[account.id] {
                    self.favoritesManager.recoverLegacyAccountFavorites(
                        accountID: account.id,
                        toScopeID: scopeID
                    )
                }
            }
        } else {
            self.favoritesScopeByAccountID = [:]
        }

        self.updateContentScopes(
            for: response.accounts,
            ownerConflict: self.didDetectFavoritesOwnerConflict,
            accountIdentityGeneration: accountIdentityGeneration
        )
    }

    private func updateContentScopes(
        for accounts: [UserAccount],
        ownerConflict: Bool,
        accountIdentityGeneration: UInt64
    ) {
        let accountIDs = Set(accounts.map(\.id))
        self.contentScopeByAccountID = self.contentScopeByAccountID.filter { accountIDs.contains($0.key) }

        for account in accounts {
            let durableScopeID = self.favoritesScopeByAccountID[account.id]
            guard var existingScope = self.contentScopeByAccountID[account.id] else {
                let provisionalKind: AccountContentScope.ProvisionalKind? = if durableScopeID != nil {
                    nil
                } else if ownerConflict {
                    .ownerConflict
                } else {
                    .initialUnresolved
                }
                self.contentScopeByAccountID[account.id] = AccountContentScope(
                    id: durableScopeID ?? self.issueProvisionalContentScopeID(
                        for: account.id,
                        accountIdentityGeneration: accountIdentityGeneration
                    ),
                    durableScopeID: durableScopeID,
                    provisionalKind: provisionalKind
                )
                continue
            }

            if ownerConflict, durableScopeID == nil {
                if existingScope.provisionalKind != .ownerConflict {
                    self.contentScopeByAccountID[account.id] = AccountContentScope(
                        id: self.issueProvisionalContentScopeID(
                            for: account.id,
                            accountIdentityGeneration: accountIdentityGeneration
                        ),
                        durableScopeID: nil,
                        provisionalKind: .ownerConflict
                    )
                }
                continue
            }

            switch (existingScope.durableScopeID, durableScopeID) {
            case let (existing?, resolved?) where existing != resolved:
                self.contentScopeByAccountID[account.id] = AccountContentScope(
                    id: resolved,
                    durableScopeID: resolved,
                    provisionalKind: nil
                )
            case (_?, nil):
                self.contentScopeByAccountID[account.id] = AccountContentScope(
                    id: self.issueProvisionalContentScopeID(
                        for: account.id,
                        accountIdentityGeneration: accountIdentityGeneration
                    ),
                    durableScopeID: nil,
                    provisionalKind: .ownerConflict
                )
            case (nil, let resolved?):
                if existingScope.provisionalKind == .ownerConflict {
                    self.contentScopeByAccountID[account.id] = AccountContentScope(
                        id: resolved,
                        durableScopeID: resolved,
                        provisionalKind: nil
                    )
                } else {
                    // Keep the initially-issued in-memory scope stable when
                    // owner metadata is merely promoted to durable.
                    existingScope.durableScopeID = resolved
                    existingScope.provisionalKind = nil
                    self.contentScopeByAccountID[account.id] = existingScope
                }
            case (nil, nil), _:
                break
            }
        }
    }

    private func issueProvisionalContentScopeID(
        for accountID: String,
        accountIdentityGeneration: UInt64
    ) -> String {
        self.contentScopeGeneration &+= 1
        return FavoritesManager.opaqueIdentityID(
            for: "session-account\u{1F}\(accountIdentityGeneration)\u{1F}\(self.contentScopeGeneration)\u{1F}\(accountID)"
        )
    }

    private func resolveFavoritesOwnerID(
        from response: AccountsListResponse,
        authState: AuthService.State
    ) -> String? {
        self.resumePendingFavoritesOwnerFinalizations()
        guard let authFingerprintID = Self.favoritesAuthFingerprintID(from: authState) else {
            return nil
        }
        let emailAliasID = Self.favoritesEmailAliasID(from: response.googleEmail)
        let authBoundOwnerID = self.favoritesOwnerIDByAliasID[authFingerprintID]
        let emailOwnerID = emailAliasID.flatMap { self.favoritesOwnerIDByAliasID[$0] }
        guard let ownerID = self.selectFavoritesOwnerID(
            authBoundOwnerID: authBoundOwnerID,
            emailOwnerID: emailOwnerID
        ) else {
            return nil
        }

        let currentAccountIDs = Set(response.accounts.map(\.id))
            .union(self.favoritesScopeByAccountID.keys)
        let sourceOwnerIDs = Set([self.favoritesOwnerID, authBoundOwnerID].compactMap(\.self))
            .subtracting([ownerID])

        let observedOwnerIDs = sourceOwnerIDs.isEmpty ? [ownerID] : Array(sourceOwnerIDs)
        for observedOwnerID in observedOwnerIDs {
            self.favoritesAccountIDsByOwnerID[observedOwnerID, default: []]
                .formUnion(currentAccountIDs)
        }
        guard self.persistFavoritesOwnerIdentity() else { return nil }

        var migrationAccountIDsBySource: [String: Set<String>] = [:]
        for sourceOwnerID in sourceOwnerIDs.sorted() {
            let migrationAccountIDs = self.favoritesAccountIDsByOwnerID[sourceOwnerID, default: []]
                .union(currentAccountIDs)
            migrationAccountIDsBySource[sourceOwnerID] = migrationAccountIDs
            guard self.favoritesManager.prepareAccountScopeMerge(
                fromOwnerID: sourceOwnerID,
                intoOwnerID: ownerID,
                accountIDs: Array(migrationAccountIDs)
            ), self.favoritesManager.commitAccountScopeMerge(
                fromOwnerID: sourceOwnerID,
                intoOwnerID: ownerID,
                accountIDs: Array(migrationAccountIDs)
            ) else {
                return self.activatableFavoritesOwnerID(sourceOwnerID)
            }
        }

        let ownerFinalizations = sourceOwnerIDs.sorted().map { sourceOwnerID in
            FavoritesOwnerFinalization(
                sourceOwnerID: sourceOwnerID,
                targetOwnerID: ownerID,
                accountIDs: migrationAccountIDsBySource[sourceOwnerID] ?? currentAccountIDs
            )
        }
        self.pendingFavoritesOwnerFinalizations.formUnion(ownerFinalizations)

        for sourceOwnerID in sourceOwnerIDs {
            for (aliasID, mappedOwnerID) in self.favoritesOwnerIDByAliasID
                where mappedOwnerID == sourceOwnerID
            {
                self.favoritesOwnerIDByAliasID[aliasID] = ownerID
            }
            self.favoritesAccountIDsByOwnerID[ownerID, default: []]
                .formUnion(self.favoritesAccountIDsByOwnerID.removeValue(forKey: sourceOwnerID) ?? [])
        }
        self.bindFavoritesOwnerAliases(
            ownerID: ownerID,
            authFingerprintID: authFingerprintID,
            emailAliasID: emailAliasID,
            emailOwnerID: emailOwnerID
        )
        if let emailAliasID {
            if self.favoritesOwnerIDByAliasID[emailAliasID] == ownerID {
                self.verifiedFavoritesOwnerID = ownerID
            } else {
                self.verifiedFavoritesOwnerID = nil
            }
        }
        self.favoritesAccountIDsByOwnerID[ownerID, default: []].formUnion(currentAccountIDs)
        guard self.persistFavoritesOwnerIdentity() else { return nil }

        for finalization in ownerFinalizations where self.finalizeFavoritesOwnerMigration(finalization) {
            self.pendingFavoritesOwnerFinalizations.remove(finalization)
        }
        _ = self.persistFavoritesOwnerIdentity()
        // A persisted credential alias is not sufficient after a new auth
        // generation because Google can reuse one SAPISID across multi-login
        // identities. Require current-generation email corroboration first;
        // later partial responses in that same generation may omit email.
        guard self.verifiedFavoritesOwnerID == ownerID else { return nil }
        return self.activatableFavoritesOwnerID(ownerID)
    }

    private func selectFavoritesOwnerID(
        authBoundOwnerID: String?,
        emailOwnerID: String?
    ) -> String? {
        let authBoundOwnerHasEmail = authBoundOwnerID.map(self.favoritesOwnerHasEmailAlias) ?? false
        if let authBoundOwnerID,
           let emailOwnerID,
           emailOwnerID != authBoundOwnerID
        {
            guard !authBoundOwnerHasEmail else {
                self.logger.warning("AccountService: Conflicting durable favorites identities; leaving scope unresolved")
                self.verifiedFavoritesOwnerID = nil
                self.didDetectFavoritesOwnerConflict = true
                return nil
            }
            return emailOwnerID
        }
        return authBoundOwnerID
            ?? emailOwnerID
            ?? self.favoritesOwnerID
            ?? UUID().uuidString.lowercased()
    }

    private func bindFavoritesOwnerAliases(
        ownerID: String,
        authFingerprintID: String,
        emailAliasID: String?,
        emailOwnerID: String?
    ) {
        self.favoritesOwnerID = ownerID
        self.favoritesOwnerIDByAliasID[authFingerprintID] = ownerID
        guard let emailAliasID else { return }

        let ownerEmailAliasIDs = self.favoritesEmailAliasIDs.filter {
            self.favoritesOwnerIDByAliasID[$0] == ownerID
        }
        // A shared browser credential can participate in Google multi-login, so
        // an unclaimed changed email is not proof that the address belongs to this
        // owner. Keep the current scope for this response, but do not persist the
        // changed alias unless it was already known or this owner has no email yet.
        if emailOwnerID == ownerID || (emailOwnerID == nil && ownerEmailAliasIDs.isEmpty) {
            self.favoritesOwnerIDByAliasID[emailAliasID] = ownerID
            self.favoritesEmailAliasIDs.insert(emailAliasID)
        } else {
            self.logger.warning("AccountService: Ignoring conflicting favorites email fingerprint")
        }
    }

    private func activatableFavoritesOwnerID(_ ownerID: String) -> String? {
        self.favoritesOwnerHasEmailAlias(ownerID) ? ownerID : nil
    }

    private func favoritesOwnerHasEmailAlias(_ ownerID: String) -> Bool {
        self.favoritesEmailAliasIDs.contains { aliasID in
            self.favoritesOwnerIDByAliasID[aliasID] == ownerID
        }
    }

    private static func favoritesAuthFingerprintID(from state: AuthService.State) -> String? {
        guard case let .loggedIn(sapisid) = state else { return nil }
        return FavoritesManager.opaqueIdentityID(for: "credential\u{1F}\(sapisid)")
    }

    private static func favoritesEmailAliasID(from googleEmail: String?) -> String? {
        guard let googleEmail = googleEmail?.trimmingCharacters(in: .whitespacesAndNewlines),
              !googleEmail.isEmpty
        else {
            return nil
        }
        return FavoritesManager.identityID(for: "email\u{1F}\(googleEmail)")
    }

    private func restoreFavoritesOwnerIdentity() {
        guard let favoritesOwnerDefaults = self.favoritesOwnerDefaults else { return }

        let backupData = self.favoritesManager.loadOwnerStateBackup()
        let defaultsData = favoritesOwnerDefaults.data(forKey: Self.favoritesOwnerStateKey)
        let restored = [backupData, defaultsData].compactMap { data -> (Data, FavoritesOwnerState)? in
            guard let data,
                  let state = try? JSONDecoder().decode(FavoritesOwnerState.self, from: data)
            else { return nil }
            return (data, state)
        }.first
        guard let (data, state) = restored else { return }

        self.favoritesOwnerIDByAliasID = state.ownerIDsByAliasID
        self.favoritesAccountIDsByOwnerID = state.accountIDsByOwnerID.mapValues(Set.init)
        self.favoritesEmailAliasIDs = Set(state.emailAliasIDs ?? [])
        self.pendingFavoritesOwnerFinalizations = Set(state.pendingFinalizations ?? [])

        // Heal either redundant copy when the other one was missing or corrupt.
        _ = self.favoritesManager.saveOwnerStateBackup(data)
        favoritesOwnerDefaults.set(data, forKey: Self.favoritesOwnerStateKey)
    }

    @discardableResult
    private func persistFavoritesOwnerIdentity() -> Bool {
        guard let favoritesOwnerDefaults = self.favoritesOwnerDefaults else { return true }
        let state = FavoritesOwnerState(
            ownerIDsByAliasID: self.favoritesOwnerIDByAliasID,
            accountIDsByOwnerID: self.favoritesAccountIDsByOwnerID.mapValues { $0.sorted() },
            emailAliasIDs: self.favoritesEmailAliasIDs.sorted(),
            pendingFinalizations: self.pendingFavoritesOwnerFinalizations.sorted { lhs, rhs in
                if lhs.sourceOwnerID != rhs.sourceOwnerID {
                    return lhs.sourceOwnerID < rhs.sourceOwnerID
                }
                return lhs.targetOwnerID < rhs.targetOwnerID
            }
        )
        guard let data = try? JSONEncoder().encode(state),
              self.favoritesManager.saveOwnerStateBackup(data)
        else { return false }
        favoritesOwnerDefaults.set(data, forKey: Self.favoritesOwnerStateKey)
        return true
    }

    private func finalizeFavoritesOwnerMigration(_ finalization: FavoritesOwnerFinalization) -> Bool {
        self.favoritesManager.finalizeAccountScopeMerge(
            fromOwnerID: finalization.sourceOwnerID,
            intoOwnerID: finalization.targetOwnerID,
            accountIDs: finalization.accountIDs
        )
    }

    private func resumePendingFavoritesOwnerFinalizations() {
        guard !self.pendingFavoritesOwnerFinalizations.isEmpty else { return }

        var didChange = false
        for finalization in Array(self.pendingFavoritesOwnerFinalizations)
            where self.finalizeFavoritesOwnerMigration(finalization)
        {
            self.pendingFavoritesOwnerFinalizations.remove(finalization)
            didChange = true
        }
        if didChange {
            _ = self.persistFavoritesOwnerIdentity()
        }
    }
}
