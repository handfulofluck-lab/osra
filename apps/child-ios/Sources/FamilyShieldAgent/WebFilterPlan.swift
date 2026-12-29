import Foundation

/// #2288, ADR-0042 D8: what the parent's web filter becomes on an iPhone. Pure, so the tests need no Screen Time;
/// `ScreenTimeController.applyWebFilter` hands it to iOS.
public struct WebFilterPlan: Equatable {
    /// Apple's limit for blocked sites, and again for exceptions (`FilterPolicy.auto(_:except:)`). Apple doesn't say
    /// what happens above it. Developers saw that iOS then blocks none of the sites and reports no error (forum
    /// threads 730444 and 804684), so a longer list is cut here.
    public static let maxSites = 50

    /// The category that Apple's adult filter stands for. iOS can't name any other category in code.
    static let adultCategory = "pornography"

    public let blocksAdultSites: Bool
    /// The parent's sites, in the parent's order, without helplines.
    public let blocked: [String]
    /// Open although the adult filter or `blocked` covers them: the helplines first (#1811), then the parent's
    /// allowed sites. iOS takes exceptions only together with the adult filter.
    public let exceptions: [String]

    public init(blockedCategories: [String], blockedDomains: [String], allowedDomains: [String], helplines: [String]) {
        blocksAdultSites = blockedCategories.contains(Self.adultCategory)
        blocked = Self.firstSites(HelplinePolicy.excludingHelplines(blockedDomains, helplines: helplines))
        exceptions = blocksAdultSites ? Self.firstSites(helplines + allowedDomains) : []
    }

    /// How many of the parent's allowed sites fit beside the helplines.
    public static func maxAllowedSites(helplines: [String]) -> Int { maxSites - firstSites(helplines).count }

    private static func firstSites(_ domains: [String]) -> [String] {
        var seen = Set<String>()
        return Array(domains.map(HelplinePolicy.normalizeDomain)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(maxSites))
    }
}
