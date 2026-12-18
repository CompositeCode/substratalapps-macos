import Foundation
import HTTPTypes
import OpenAPIRuntime
import Testing
@testable import SubstratalKit

@Suite("Billing")
struct BillingTests {
    typealias Status = BillingService.SubscriptionStatus

    /// Answers each request with the next canned response and records what was sent.
    final class StubTransport: ClientTransport, @unchecked Sendable {
        struct Reply {
            var status: HTTPResponse.Status
            var headers: HTTPFields = [:]
            var body: String
        }

        private let lock = NSLock()
        private var replies: [Reply]
        private(set) var requests: [HTTPRequest] = []

        init(_ replies: [Reply]) { self.replies = replies }

        func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (HTTPResponse, HTTPBody?) {
            let reply = lock.withLock {
                requests.append(request)
                return replies.removeFirst()
            }
            var headers = reply.headers
            headers[.contentType] = "application/json"
            return (HTTPResponse(status: reply.status, headerFields: headers), HTTPBody(reply.body))
        }
    }

    func service(_ replies: [StubTransport.Reply]) -> (BillingService, StubTransport) {
        let transport = StubTransport(replies)
        let client = Client(
            serverURL: URL(string: "https://api.substratalapps.com")!,
            configuration: Configuration(dateTranscoder: .iso8601WithFractionalSeconds),
            transport: transport,
            middlewares: [IdempotencyMiddleware(), IfMatchMiddleware()]
        )
        return (BillingService(client: client), transport)
    }

    static let idempotencyKey = HTTPField.Name("Idempotency-Key")!
    static let ifMatch = HTTPField.Name("If-Match")!
    static let etag = HTTPField.Name("ETag")!
    static let retryAfter = HTTPField.Name("Retry-After")!

    let returnURL = URL(string: "https://hub.substratalapps.com/billing/return")!
    let redirect = #"{"url":"https://pay.example/c/1","expires_at":"2026-12-18T10:00:00.000Z"}"#

    // MARK: Rules

    @Test("active, trialing and past_due cover their users; the rest don't", arguments: Status.allCases)
    func coversUser(_ status: Status) {
        #expect(status.coversUser == [.active, .trialing, .pastDue].contains(status))
    }

    /// A person whose only cover, if any, is their own subscription in `status`.
    func own(_ status: Status) -> BillingService.UserSubscription {
        .init(
            userId: "usr_1",
            plan: status.coversUser ? .standard : .free,
            planSources: status.coversUser ? [.init(_type: .user, id: "usr_1")] : [],
            subscription: .init(status: status)
        )
    }

    @Test("Upgrade when the own subscription is one a new checkout replaces", arguments: Status.allCases)
    func canUpgrade(_ status: Status) {
        let replaceable: [Status] = [.incomplete, .incompleteExpired, .canceled, .unpaid]
        // paused covers nobody, so it has no plan source either: nothing covers them.
        #expect(own(status).canUpgrade == (replaceable.contains(status) || !status.coversUser))
    }

    @Test("Covered by an organization: upgrade only when the own subscription is replaceable", arguments: Status.allCases)
    func canUpgradeWhileOrgCovered(_ status: Status) {
        let covered = BillingService.UserSubscription(
            plan: .standard,
            planSources: [.init(_type: .organization, id: "org_1")],
            subscription: .init(status: status)
        )
        #expect(covered.canUpgrade == [.incomplete, .incompleteExpired, .canceled, .unpaid].contains(status))
    }

    @Test("Manage billing once a checkout completed", arguments: Status.allCases)
    func canManageBilling(_ status: Status) {
        #expect(own(status).canManageBilling == (status != .incomplete))
    }

    @Test("No subscription: upgrade, and nothing to manage")
    func neverSubscribed() {
        let free = BillingService.UserSubscription(userId: "usr_1", plan: .free, planSources: [], subscription: nil)
        #expect(free.canUpgrade)
        #expect(!free.canManageBilling)
        #expect(!free.isDoublyCovered)
    }

    @Test("Covered by an organization: no upgrade")
    func orgCovered() {
        let covered = BillingService.UserSubscription(plan: .standard, planSources: [.init(_type: .organization, id: "org_1")])
        #expect(!covered.canUpgrade)
        #expect(!covered.isDoublyCovered)
    }

    @Test("Doubly covered when both their own and an organization's subscription cover them")
    func doublyCovered() {
        let both = BillingService.UserSubscription(
            plan: .standard,
            planSources: [.init(_type: .user, id: "usr_1"), .init(_type: .organization, id: "org_1")],
            subscription: .init(status: .active)
        )
        #expect(both.isDoublyCovered)
        #expect(both.canManageBilling)
        #expect(!both.canUpgrade)
    }

    // MARK: Prices

    @Test("Prices read from unit_amount in cents")
    func priceFormatting() {
        let month = BillingPrice(interval: .month, unitAmount: 699)
        let year = BillingPrice(interval: .year, unitAmount: 7699)
        #expect(month.perInterval == "$6.99 per month")
        #expect(year.perInterval == "$76.99 per year")
        #expect(month.perUser == "$6.99 per user a month")
        #expect(year.perUser == "$76.99 per user a year")
        #expect(BillingPrice(.init(plan: .standard, interval: .year, unitAmount: 7699, currency: .usd)) == year)
        #expect(BillingPrice(BillingService.Subscription(interval: .month, unitAmount: 699, currency: .usd)) == month)
        #expect(BillingPrice(BillingService.Subscription()) == nil)
        #expect(BillingPrice(BillingService.Subscription(unitAmount: 7699)) == nil)
    }

    @Test("Yearly saving is 12 × monthly − yearly")
    func yearlySaving() {
        #expect(BillingPrice.yearlySaving(in: BillingPrice.fallback) == "$6.89")
        #expect(BillingPrice.yearlySaving(in: [BillingPrice(interval: .month, unitAmount: 699)]) == nil)
        #expect(BillingPrice.yearlySaving(in: [
            BillingPrice(interval: .month, unitAmount: 100), BillingPrice(interval: .year, unitAmount: 1200),
        ]) == nil)
    }

    // MARK: Copy

    @Test("Every status has its label")
    func statusLabels() {
        let expected: [Status: String] = [
            .active: "Active", .trialing: "Trial", .pastDue: "Payment issue", .canceled: "Canceled",
            .unpaid: "Unpaid", .incomplete: "Checkout not finished", .incompleteExpired: "Checkout expired", .paused: "Paused",
        ]
        for status in Status.allCases {
            #expect(BillingCopy.label(status) == expected[status])
            #expect(BillingCopy.statusLabel(.init(status: status, cancelAtPeriodEnd: false)) == expected[status])
        }
    }

    @Test("Cancel at period end shows the end date")
    func endsOn() {
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        let ending = BillingService.Subscription(status: .active, currentPeriodEnd: end, cancelAtPeriodEnd: true)
        let date: BillingCopy.DateFormat = { _ in "Jan 15, 2027" }
        #expect(BillingCopy.statusLabel(ending, date: date) == "Ends Jan 15, 2027")
        #expect(BillingCopy.statusHelp(ending, date: date) == "Standard access continues until Jan 15, 2027.")
        #expect(BillingCopy.statusHelp(.init(status: .pastDue)) == "We couldn't charge your card. Update it in Manage billing.")
        #expect(BillingCopy.statusHelp(.init(status: .trialing, currentPeriodEnd: end), date: date) == "Trial ends Jan 15, 2027")
        #expect(BillingCopy.statusHelp(.init(status: .active)) == nil)
    }

    @Test("Member scope labels")
    func scopeLabels() {
        #expect(BillingCopy.label(.allMembers) == "Everyone in the organization")
        #expect(BillingCopy.label(.allowlist) == "Only selected members")
        #expect(BillingCopy.label(.denylist) == "Everyone except selected members")
    }

    @Test("Billing error codes map to their copy")
    func errorCopy() {
        func message(_ code: String, retryAfter: Int? = nil, name: String? = nil) -> String? {
            BillingCopy.message(for: APIProblem(status: 409, code: code, message: "api text", retryAfter: retryAfter), name: name)
        }
        #expect(message("subscription_exists") == "You already have a subscription.")
        #expect(message("no_billing_account") == "There's no billing account yet. Subscribe first.")
        #expect(message("plan_requires_sales") == "Business and enterprise plans are arranged with sales.")
        #expect(message("subscription_not_found") == "This organization doesn't have a subscription yet.")
        #expect(message("member_override_not_a_member", name: "Ada") == "Ada isn't an active member of this organization.")
        #expect(message("test_mode_billing_unavailable") == "Billing isn't available in test mode here.")
        #expect(message("billing_unavailable", retryAfter: 30) == "Billing is temporarily unavailable. Try again in 30s.")
        #expect(message("billing_unavailable") == "Billing is temporarily unavailable. Try again shortly.")
        #expect(message("version_conflict") == "This changed since you opened it.")
        #expect(message("forbidden") == nil)
    }

    // MARK: Requests

    @Test("Subscription decodes whether it's null or present")
    func decodesSubscription() async throws {
        let (billing, transport) = service([
            .init(status: .ok, body: #"{"user_id":"usr_1","plan":"free","plan_sources":[],"subscription":null}"#),
            .init(status: .ok, body: #"{"user_id":"usr_1","plan":"standard","plan_sources":[{"type":"user","id":"usr_1"}],"subscription":{"id":"sbs_1","status":"past_due","unit_amount":699,"currency":"usd","interval":"month","cancel_at_period_end":false}}"#),
        ])
        let none = try await billing.userSubscription()
        #expect(none.subscription == nil)
        let paying = try await billing.userSubscription()
        #expect(paying.subscription?.status == .pastDue)
        #expect(paying.canManageBilling)
        #expect(transport.requests.first?.path == "/users/me/subscription")
    }

    @Test("A retry of the same checkout attempt reuses its Idempotency-Key; a new attempt doesn't")
    func idempotencyKey() async throws {
        let (billing, transport) = service(Array(repeating: .init(status: .created, body: redirect), count: 3))
        let attempt = BillingService.CheckoutAttempt()
        _ = try await billing.createUserCheckout(successURL: returnURL, cancelURL: returnURL, attempt: attempt)
        _ = try await billing.createUserCheckout(successURL: returnURL, cancelURL: returnURL, attempt: attempt)
        _ = try await billing.createUserCheckout(successURL: returnURL, cancelURL: returnURL, attempt: .init())
        let keys = transport.requests.map { $0.headerFields[Self.idempotencyKey] }
        #expect(keys[0] == attempt.idempotencyKey)
        #expect(keys[1] == attempt.idempotencyKey)
        #expect(keys[2] != nil && keys[2] != attempt.idempotencyKey)
    }

    @Test("The ETag from a read goes back as If-Match, and the new one is returned")
    func etagRoundTrip() async throws {
        let body = #"{"organization_id":"org_1","plan":"standard","subscription":{"id":"sbs_2","status":"active","member_scope":"allowlist"}}"#
        let (billing, transport) = service([
            .init(status: .ok, headers: [Self.etag: #"W/"7""#], body: body),
            .init(status: .ok, headers: [Self.etag: #"W/"8""#], body: body),
        ])
        let read = try await billing.organizationSubscription("org_1")
        #expect(read.etag == #"W/"7""#)
        #expect(read.value.subscription?.memberScope == .allowlist)
        let saved = try await billing.updateOrganizationSubscription("org_1", scope: .allowlist, overrides: ["usr_2"], ifMatch: read.etag)
        #expect(transport.requests[1].method == .patch)
        #expect(transport.requests[1].headerFields[Self.ifMatch] == #"W/"7""#)
        #expect(saved.etag == #"W/"8""#)
    }

    @Test("409 version_conflict on a stale If-Match")
    func versionConflict() async throws {
        let (billing, _) = service([
            .init(status: .conflict, body: #"{"error":{"code":"version_conflict","message":"stale"}}"#),
        ])
        let error = await #expect(throws: APIProblem.self) {
            _ = try await billing.updateOrganizationSubscription("org_1", scope: .allMembers, overrides: nil, ifMatch: #"W/"6""#)
        }
        #expect(error?.code == "version_conflict")
        #expect(error?.status == 409)
    }

    @Test("503 billing_unavailable carries Retry-After")
    func retryAfter() async throws {
        let (billing, _) = service([
            .init(status: .serviceUnavailable, headers: [Self.retryAfter: "30"], body: #"{"error":{"code":"billing_unavailable","message":"later"}}"#),
        ])
        let error = await #expect(throws: APIProblem.self) {
            _ = try await billing.createUserPortal(returnURL: returnURL)
        }
        #expect(error?.status == 503)
        #expect(error?.retryAfter == 30)
        #expect(error.flatMap { BillingCopy.message(for: $0) } == "Billing is temporarily unavailable. Try again in 30s.")
    }
}
