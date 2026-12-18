import Foundation
import SubstratalAPI

/// D11 Plan & Billing: plans, prices, subscriptions, and the hand-offs to the
/// payment page and billing portal (BIL-01..03).
public struct BillingService: Sendable {
    public typealias UserSubscription = Components.Schemas.UserSubscription
    public typealias OrganizationSubscription = Components.Schemas.OrganizationSubscription
    public typealias Subscription = Components.Schemas.Subscription
    public typealias SubscriptionStatus = Components.Schemas.SubscriptionStatus
    public typealias PlanSource = Components.Schemas.PlanSource
    public typealias RedirectSession = Components.Schemas.RedirectSession
    public typealias PlanPrice = Components.Schemas.PlanPrice
    public typealias Interval = Components.Schemas.BillingInterval
    public typealias MemberScope = Components.Schemas.EntitlementMemberScope

    /// A value and the ETag to send back as If-Match.
    public struct Versioned<Value: Sendable>: Sendable {
        public let value: Value
        public let etag: String?

        public init(value: Value, etag: String?) {
            self.value = value
            self.etag = etag
        }
    }

    /// One person-initiated checkout: create it once per tap, and pass the same
    /// attempt to a retry so the API returns the same session instead of a second one.
    public struct CheckoutAttempt: Equatable, Sendable {
        public let idempotencyKey: String

        public init(idempotencyKey: String = UUID().uuidString.lowercased()) {
            self.idempotencyKey = idempotencyKey
        }
    }

    let client: Client

    public init(client: Client) { self.client = client }

    // MARK: Individual

    /// `GET /users/{id}/subscription`; `"me"` for the signed-in person.
    public func userSubscription(_ id: String = "me") async throws -> UserSubscription {
        let output = try await client.billing_getUserSubscription(
            path: .init(id: id),
            headers: .init(substratalVersion: APIVersion.current)
        )
        guard case .ok(let ok) = output else { throw APIProblem.from(output) }
        return try ok.body.json
    }

    /// `GET /billing/prices`: Standard's price per interval. Can hold one price.
    public func prices() async throws -> [PlanPrice] {
        let output = try await client.billing_listPrices(headers: .init(substratalVersion: APIVersion.current))
        guard case .ok(let ok) = output else { throw APIProblem.from(output) }
        return try ok.body.json.data
    }

    /// `POST /users/me/billing/checkout-sessions` for Standard.
    public func createUserCheckout(
        interval: Interval = .month,
        successURL: URL,
        cancelURL: URL,
        attempt: CheckoutAttempt
    ) async throws -> RedirectSession {
        let output = try await client.billing_createUserCheckoutSession(
            headers: .init(substratalVersion: APIVersion.current, idempotencyKey: attempt.idempotencyKey),
            body: .json(Self.checkout(interval, successURL, cancelURL))
        )
        guard case .created(let created) = output else { throw APIProblem.from(output) }
        return try created.body.json
    }

    /// `POST /users/me/billing/checkout-sessions/{session_id}/confirm`, on return
    /// from the payment page: applies a completed checkout without waiting for the webhook.
    public func confirmUserCheckout(sessionID: String) async throws -> UserSubscription {
        let output = try await client.billing_confirmUserCheckoutSession(
            path: .init(sessionId: sessionID),
            headers: .init(substratalVersion: APIVersion.current)
        )
        guard case .ok(let ok) = output else { throw APIProblem.from(output) }
        return try ok.body.json
    }

    /// `POST /users/me/billing/portal-sessions`.
    public func createUserPortal(returnURL: URL) async throws -> RedirectSession {
        let output = try await client.billing_createUserPortalSession(
            headers: .init(substratalVersion: APIVersion.current),
            body: .json(.init(returnUrl: returnURL.absoluteString))
        )
        guard case .created(let created) = output else { throw APIProblem.from(output) }
        return try created.body.json
    }

    // MARK: Organization

    /// `GET /organizations/{id}/subscription`.
    public func organizationSubscription(_ id: String) async throws -> Versioned<OrganizationSubscription> {
        let output = try await client.billing_getOrganizationSubscription(
            path: .init(id: id),
            headers: .init(substratalVersion: APIVersion.current)
        )
        guard case .ok(let ok) = output else { throw APIProblem.from(output) }
        return Versioned(value: try ok.body.json, etag: ok.headers.eTag)
    }

    /// `PATCH /organizations/{id}/subscription`: who the subscription covers.
    /// 409 `version_conflict` when `ifMatch` is stale.
    public func updateOrganizationSubscription(
        _ id: String,
        scope: MemberScope?,
        overrides: [String]?,
        ifMatch: String?
    ) async throws -> Versioned<OrganizationSubscription> {
        let output = try await client.billing_updateOrganizationSubscription(
            path: .init(id: id),
            headers: .init(substratalVersion: APIVersion.current, ifMatch: ifMatch),
            body: .json(.init(memberScope: scope, memberOverrides: overrides))
        )
        guard case .ok(let ok) = output else { throw APIProblem.from(output) }
        return Versioned(value: try ok.body.json, etag: ok.headers.eTag)
    }

    /// `POST /organizations/{id}/billing/checkout-sessions` for Standard.
    public func createOrganizationCheckout(
        _ id: String,
        interval: Interval = .month,
        scope: MemberScope? = nil,
        overrides: [String]? = nil,
        successURL: URL,
        cancelURL: URL,
        attempt: CheckoutAttempt
    ) async throws -> RedirectSession {
        let output = try await client.billing_createOrganizationCheckoutSession(
            path: .init(id: id),
            headers: .init(substratalVersion: APIVersion.current, idempotencyKey: attempt.idempotencyKey),
            body: .json(.init(
                value1: Self.checkout(interval, successURL, cancelURL),
                value2: .init(memberScope: scope, memberOverrides: overrides)
            ))
        )
        guard case .created(let created) = output else { throw APIProblem.from(output) }
        return try created.body.json
    }

    /// `POST /organizations/{id}/billing/checkout-sessions/{session_id}/confirm`.
    public func confirmOrganizationCheckout(_ id: String, sessionID: String) async throws -> Versioned<OrganizationSubscription> {
        let output = try await client.billing_confirmOrganizationCheckoutSession(
            path: .init(id: id, sessionId: sessionID),
            headers: .init(substratalVersion: APIVersion.current)
        )
        guard case .ok(let ok) = output else { throw APIProblem.from(output) }
        return Versioned(value: try ok.body.json, etag: ok.headers.eTag)
    }

    /// `POST /organizations/{id}/billing/portal-sessions`.
    public func createOrganizationPortal(_ id: String, returnURL: URL) async throws -> RedirectSession {
        let output = try await client.billing_createOrganizationPortalSession(
            path: .init(id: id),
            headers: .init(substratalVersion: APIVersion.current),
            body: .json(.init(returnUrl: returnURL.absoluteString))
        )
        guard case .created(let created) = output else { throw APIProblem.from(output) }
        return try created.body.json
    }

    private static func checkout(_ interval: Interval, _ success: URL, _ cancel: URL) -> Components.Schemas.CheckoutSessionCreate {
        .init(plan: .standard, interval: interval, successUrl: success.absoluteString, cancelUrl: cancel.absoluteString)
    }
}

// MARK: - Rules (SCREEN-SPECS BIL-01, COPY-AND-STATES)

public extension Components.Schemas.SubscriptionStatus {
    /// active, trialing and past_due cover their users with Standard; the rest don't.
    var coversUser: Bool {
        switch self {
        case .active, .trialing, .pastDue: true
        case .canceled, .unpaid, .incomplete, .incompleteExpired, .paused: false
        }
    }
}

public extension Components.Schemas.UserSubscription {
    /// Upgrade to Standard: nothing covers them, or their own subscription is one
    /// a new checkout replaces.
    var canUpgrade: Bool {
        if planSources?.isEmpty ?? true { return true }
        switch subscription?.status {
        case .incomplete, .incompleteExpired, .canceled, .unpaid: return true
        default: return false
        }
    }

    /// Manage billing: they've completed a checkout (own subscription exists and isn't incomplete).
    var canManageBilling: Bool {
        guard let subscription else { return false }
        return subscription.status != .incomplete
    }

    /// Covered by their own subscription and an organization's at once.
    var isDoublyCovered: Bool {
        let types = Set((planSources ?? []).map(\._type))
        return types.contains(.user) && types.contains(.organization)
    }
}

/// Standard's price, from `GET /billing/prices` or a subscription's
/// `unit_amount`, in cents per user per interval.
public struct BillingPrice: Equatable, Sendable {
    public let interval: Components.Schemas.BillingInterval
    public let unitAmount: Int
    public let currency: String

    public init(interval: Components.Schemas.BillingInterval, unitAmount: Int, currency: String = "usd") {
        self.interval = interval
        self.unitAmount = unitAmount
        self.currency = currency
    }

    public init(_ price: Components.Schemas.PlanPrice) {
        self.init(interval: price.interval, unitAmount: price.unitAmount, currency: price.currency.rawValue)
    }

    /// A subscription's own price, when it carries one.
    public init?(_ subscription: Components.Schemas.Subscription) {
        guard let amount = subscription.unitAmount, let interval = subscription.interval else { return nil }
        self.init(interval: interval, unitAmount: amount, currency: subscription.currency?.rawValue ?? "usd")
    }

    /// Shown when `GET /billing/prices` fails: today's prices (COPY-AND-STATES).
    public static let fallback: [BillingPrice] = [
        BillingPrice(interval: .month, unitAmount: 699),
        BillingPrice(interval: .year, unitAmount: 7699),
    ]

    /// "$6.99"
    public var amount: String { Self.money(unitAmount, currency) }

    /// "$6.99 per month" / "$76.99 per year"
    public var perInterval: String { "\(amount) per \(interval.rawValue)" }

    /// "$6.99 per user a month" / "$76.99 per user a year"
    public var perUser: String { "\(amount) per user a \(interval.rawValue)" }

    /// What a year costs on monthly billing minus the yearly price: "Yearly saves {amount}".
    /// Nil unless both prices are known and yearly is cheaper.
    public static func yearlySaving(in prices: [BillingPrice]) -> String? {
        guard let month = prices.first(where: { $0.interval == .month }),
              let year = prices.first(where: { $0.interval == .year }) else { return nil }
        let saving = 12 * month.unitAmount - year.unitAmount
        return saving > 0 ? money(saving, year.currency) : nil
    }

    static func money(_ cents: Int, _ currency: String) -> String {
        (Decimal(cents) / 100).formatted(.currency(code: currency.uppercased()).locale(Locale(identifier: "en_US")))
    }
}
