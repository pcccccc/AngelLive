import Testing
import AngelLiveCore

struct HomeStartupTabPolicyTests {
    typealias Policy = HomeStartupTabPolicy

    @Test func defaultsToRecommendations() {
        #expect(Policy().initialTab(hasAvailablePlugins: true) == .recommendations)
    }

    @Test(arguments: [true, false], [Policy.Availability.unconfirmed, .available])
    func preferenceOnlyChangesInitialSelection(prefersRecommendations: Bool, availability: Policy.Availability) {
        let policy = Policy(prefersRecommendations: prefersRecommendations)
        #expect(policy.initialTab(hasAvailablePlugins: true) == (prefersRecommendations ? .recommendations : .favorites))
        #expect(policy.initialTab(hasAvailablePlugins: false) == .favorites)
        #expect(availability.showsHomeTab(hasAvailablePlugins: true))
        #expect(!availability.shouldFallBackToFavorites(isHomeSelected: true))
    }

    @Test(arguments: [Policy.Availability.unconfirmed, .available, .unavailable], [true, false])
    func homeVisibilityDependsOnPluginsAndHost(availability: Policy.Availability, keepsUnavailable: Bool) {
        #expect(!availability.showsHomeTab(hasAvailablePlugins: false, keepsUnavailableHome: keepsUnavailable))
        let visible = availability.showsHomeTab(hasAvailablePlugins: true, keepsUnavailableHome: keepsUnavailable)
        switch availability {
        case .unconfirmed, .available:
            #expect(visible)
        case .unavailable:
            #expect(visible == keepsUnavailable)
        }
    }

    @Test func onlyConfirmedAbsenceDisplacesHome() {
        #expect(!Policy.Availability.unconfirmed.shouldFallBackToFavorites(isHomeSelected: true))
        #expect(!Policy.Availability.available.shouldFallBackToFavorites(isHomeSelected: true))
        #expect(Policy.Availability.unavailable.shouldFallBackToFavorites(isHomeSelected: true))
    }

    @Test(arguments: [Policy.Availability.unconfirmed, .available, .unavailable])
    func settingsAndOtherTabsKeepSelection(availability: Policy.Availability) {
        #expect(!availability.shouldFallBackToFavorites(isHomeSelected: false))
    }
}
