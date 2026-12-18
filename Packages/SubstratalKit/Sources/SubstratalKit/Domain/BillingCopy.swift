import Foundation
import SubstratalAPI

/// Plan & Billing strings, verbatim from COPY-AND-STATES, except the two
/// fallbacks marked below, which the spec doesn't cover. In the package rather
/// than a view because every billing screen (BIL-01..04, ACC-08, USR-03) shares them.
public enum BillingCopy {
    public typealias DateFormat = @Sendable (Date) -> String

    public static let mediumDate: DateFormat = { $0.formatted(date: .abbreviated, time: .omitted) }

    /// The status badge for a subscription: "Ends {date}" once it's set to cancel.
    public static func statusLabel(_ subscription: Components.Schemas.Subscription, date: DateFormat = mediumDate) -> String? {
        if subscription.cancelAtPeriodEnd == true, let end = subscription.currentPeriodEnd {
            return "Ends \(date(end))"
        }
        return subscription.status.map(label)
    }

    /// The line under the badge, where there is one.
    public static func statusHelp(_ subscription: Components.Schemas.Subscription, date: DateFormat = mediumDate) -> String? {
        if subscription.cancelAtPeriodEnd == true, let end = subscription.currentPeriodEnd {
            return "Standard access continues until \(date(end))."
        }
        switch subscription.status {
        case .trialing: return subscription.currentPeriodEnd.map { "Trial ends \(date($0))" }
        case .pastDue: return "We couldn't charge your card. Update it in Manage billing."
        default: return nil
        }
    }

    public static func label(_ status: Components.Schemas.SubscriptionStatus) -> String {
        switch status {
        case .active: "Active"
        case .trialing: "Trial"
        case .pastDue: "Payment issue"
        case .canceled: "Canceled"
        case .unpaid: "Unpaid"
        case .incomplete: "Checkout not finished"
        case .incompleteExpired: "Checkout expired"
        case .paused: "Paused"
        }
    }

    public static func label(_ plan: Components.Schemas.Plan) -> String {
        switch plan {
        case .free: "Free"
        case .standard: "Standard"
        }
    }

    public static func label(_ scope: Components.Schemas.EntitlementMemberScope) -> String {
        switch scope {
        case .allMembers: "Everyone in the organization"
        case .allowlist: "Only selected members"
        case .denylist: "Everyone except selected members"
        }
    }

    /// The message for a billing error, or nil when the code isn't billing's and
    /// the screen should fall back to its usual handling. `name` fills
    /// `member_override_not_a_member` (without one: "Someone you chose", not in the spec).
    public static func message(for problem: APIProblem, name: String? = nil) -> String? {
        switch problem.code {
        case "subscription_exists": "You already have a subscription."
        case "no_billing_account": "There's no billing account yet. Subscribe first."
        case "plan_requires_sales": "Business and enterprise plans are arranged with sales."
        case "subscription_not_found": "This organization doesn't have a subscription yet."
        case "member_override_not_a_member": "\(name ?? "Someone you chose") isn't an active member of this organization."
        case "test_mode_billing_unavailable": "Billing isn't available in test mode here."
        case "billing_unavailable":
            problem.retryAfter.map { "Billing is temporarily unavailable. Try again in \($0)s." }
                ?? "Billing is temporarily unavailable. Try again shortly." // no Retry-After: not in the spec
        case "version_conflict": "This changed since you opened it."
        default: nil
        }
    }
}
