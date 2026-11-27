import Foundation

enum AuthInputValidator {
    static let minimumPasswordLength = 8
    static let maximumPasswordLength = 128
    static let maximumEmailLength = 254
    static let maximumDisplayNameLength = 60

    static func normalizeEmail(_ rawEmail: String) -> String {
        rawEmail
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    static func normalizeDisplayName(_ rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(maximumDisplayNameLength))
    }

    static func validateEmail(_ rawEmail: String) -> String? {
        let email = normalizeEmail(rawEmail)
        guard !email.isEmpty else {
            return "Enter your email address."
        }
        guard email.count <= maximumEmailLength else {
            return "Email address must be \(maximumEmailLength) characters or fewer."
        }

        let pattern = #"^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#
        guard email.range(of: pattern, options: .regularExpression) != nil else {
            return "Enter a valid email address."
        }

        return nil
    }

    static func validatePasswordForSignIn(_ password: String) -> String? {
        guard !password.isEmpty else {
            return "Enter your password."
        }
        return nil
    }

    static func validatePasswordForSignUp(_ password: String, confirmPassword: String) -> String? {
        guard password.count >= minimumPasswordLength else {
            return "Password must be at least \(minimumPasswordLength) characters."
        }
        guard password.count <= maximumPasswordLength else {
            return "Password must be \(maximumPasswordLength) characters or fewer."
        }
        guard !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Password cannot be blank spaces."
        }
        guard password == confirmPassword else {
            return "Passwords do not match."
        }
        return nil
    }
}
