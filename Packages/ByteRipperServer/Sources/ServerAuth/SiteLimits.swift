import Foundation

/// The numbers of the site at the public entrance, all in one place
/// (`Design/SERVER_ACCOUNTS.md` §9).
public struct SiteLimits: Equatable, Sendable {
    /// A session ends this long after its last request, and this long after it
    /// began in any case.
    public var sessionIdle: TimeInterval = 14 * 24 * 3600
    public var sessionLongest: TimeInterval = 90 * 24 * 3600

    /// Failed sign-ins of one address.
    public var addressMinute = 5
    public var addressHour = 30
    /// Failed sign-ins of one login from everywhere, but for the browsers it
    /// was signed in from before: each of those has a share of its own.
    public var loginHour = 50
    public var browserHour = 20
    /// Wrong old passwords of one account that is signed in.
    public var changeHour = 10
    /// Sign-ins and changes of the password that went well, of one account.
    public var rightHour = 60
    /// Sessions of one account at once: the oldest go.
    public var sessions = 20
    /// Tokens of one account made or renewed in a day.
    public var tokensDay = 20
    /// Browsers remembered of an account.
    public var browsers = 10
    /// Addresses, and logins, remembered at once.
    public var remembered = 10_000

    /// Passwords hashed at once, and how many of those a browser nobody has
    /// signed in from may take: the rest is kept for the others.
    public var hashes = 2
    public var strangersHashes = 1
    /// Those who wait for a place, of each kind, and for how long.
    public var waiting = 8
    public var wait: TimeInterval = 10

    public init() {}
}
