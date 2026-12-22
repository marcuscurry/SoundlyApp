import SwiftUI

private enum EmailFormMode: String, CaseIterable, Identifiable {
    case signIn = "Sign In"
    case signUp = "Create Account"

    var id: String { rawValue }
}

struct AuthGateView: View {
    var isPresentedModally: Bool = false
    var isBackdropAnimationPaused: Bool = false

    @Environment(AuthManager.self) private var authManager
    @Environment(\.dismiss) private var dismiss

    @State private var mode: EmailFormMode = .signIn
    @State private var displayName = ""
    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var isShowingPassword = false
    @State private var isShowingPasswordResetSheet = false

    @FocusState private var focusedField: FocusedField?

    private enum FocusedField: Hashable {
        case displayName
        case email
        case password
        case confirmPassword
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ZStack {
                    ambientBackdrop

                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 32) {
                            Spacer(minLength: 24)

                            Text("SOUNDLY")
                                .font(.system(size: 26, weight: .heavy))
                                .tracking(6)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .center)

                            LiquidGlassGroup(spacing: 12) {
                                VStack(spacing: 12) {
                                    modePillToggle

                                    if let errorMessage = authManager.errorMessage {
                                        feedbackPill(
                                            message: errorMessage,
                                            systemImage: "exclamationmark.circle.fill",
                                            tint: .red
                                        )
                                    } else if let statusMessage = authManager.statusMessage {
                                        feedbackPill(
                                            message: statusMessage,
                                            systemImage: "checkmark.circle.fill",
                                            tint: .green
                                        )
                                    }

                                    formFields

                                    submitButton

                                    if mode == .signIn {
                                        Button {
                                            authManager.clearMessages()
                                            isShowingPasswordResetSheet = true
                                        } label: {
                                            Text("Forgot password?")
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .padding(.top, 2)
                                    }

                                    orDivider

                                    socialSignInPills

                                    if !isPresentedModally {
                                        guestEntrySection
                                    }
                                }
                                .padding(20)
                                .liquidGlassCard(cornerRadius: 34)
                            }
                            .frame(maxWidth: 400)

                            Spacer(minLength: 32)
                        }
                        .padding(.horizontal, 24)
                        .frame(minHeight: proxy.size.height)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .toolbar(isPresentedModally ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                if isPresentedModally {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            authManager.clearMessages()
                            dismiss()
                        }
                    }
                }
            }
            .sheet(isPresented: $isShowingPasswordResetSheet) {
                PasswordResetSheet(initialEmail: email)
            }
        }
    }

    private var guestEntrySection: some View {
        VStack(spacing: 6) {
            Button {
                focusedField = nil
                authManager.continueAsGuest()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "tram.fill")
                        .font(.caption.weight(.semibold))
                    Text("Continue without Account")
                        .font(.footnote.weight(.semibold))
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(authManager.isSubmitting)

            Text("Stations, routes & Ride Stats stay on device. Sign in anytime to sync.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
        }
        .padding(.top, 2)
    }

    private var ambientBackdrop: some View {
        AuthTransitTracksBackdropView(isPaused: isBackdropAnimationPaused)
    }

    private var modePillToggle: some View {
        SlidingLiquidGlassPicker(
            items: EmailFormMode.allCases.map { item in
                SlidingLiquidGlassPicker<EmailFormMode>.Item(
                    title: item.rawValue,
                    value: item
                )
            },
            selection: $mode,
            height: 34
        )
        .onChange(of: mode) {
            authManager.clearMessages()
            confirmPassword = ""
        }
        .padding(.bottom, 2)
    }

    private var formFields: some View {
        VStack(spacing: 10) {
            if mode == .signUp {
                pillInputRow(systemImage: "person", isFocused: focusedField == .displayName) {
                    TextField("Name (optional)", text: $displayName)
                        .font(.subheadline)
                        .textContentType(.name)
                        .submitLabel(.next)
                        .focused($focusedField, equals: .displayName)
                        .onSubmit { focusedField = .email }
                }
            }

            pillInputRow(systemImage: "envelope", isFocused: focusedField == .email) {
                TextField("Email", text: $email)
                    .font(.subheadline)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(mode == .signIn ? .username : .emailAddress)
                    .submitLabel(.next)
                    .focused($focusedField, equals: .email)
                    .onSubmit { focusedField = .password }
            }

            pillInputRow(systemImage: "lock", isFocused: focusedField == .password) {
                Group {
                    if isShowingPassword {
                        TextField(mode == .signIn ? "Password" : "Password (8+ characters)", text: $password)
                    } else {
                        SecureField(mode == .signIn ? "Password" : "Password (8+ characters)", text: $password)
                    }
                }
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(mode == .signIn ? .password : .newPassword)
                .submitLabel(mode == .signIn ? .go : .next)
                .focused($focusedField, equals: .password)
                .onSubmit {
                    if mode == .signIn {
                        submitEmailForm()
                    } else {
                        focusedField = .confirmPassword
                    }
                }

                Button {
                    isShowingPassword.toggle()
                } label: {
                    Image(systemName: isShowingPassword ? "eye.slash" : "eye")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isShowingPassword ? "Hide password" : "Show password")
            }

            if mode == .signUp {
                pillInputRow(systemImage: "checkmark.shield", isFocused: focusedField == .confirmPassword) {
                    Group {
                        if isShowingPassword {
                            TextField("Confirm password", text: $confirmPassword)
                        } else {
                            SecureField("Confirm password", text: $confirmPassword)
                        }
                    }
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.newPassword)
                    .submitLabel(.go)
                    .focused($focusedField, equals: .confirmPassword)
                    .onSubmit { submitEmailForm() }
                }
            }
        }
    }

    private func pillInputRow<Content: View>(
        systemImage: String,
        isFocused: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.medium))
                .foregroundStyle(isFocused ? Color.accentColor : .secondary)
                .frame(width: 16)

            content()
        }
        .padding(.horizontal, 18)
        .frame(height: 44)
        .liquidGlassCapsule(
            tint: isFocused ? Color.accentColor.opacity(0.18) : nil,
            interactive: true
        )
    }

    private var submitButton: some View {
        Button(action: submitEmailForm) {
            HStack(spacing: 8) {
                if authManager.isSubmitting && authManager.activeSocialProvider == nil {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                }
                Text(mode == .signIn ? "Sign In" : "Create Account")
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .liquidGlassCapsule(tint: .accentColor, interactive: true)
        }
        .buttonStyle(.plain)
        .disabled(authManager.isSubmitting)
        .opacity(authManager.isSubmitting ? 0.7 : 1)
    }

    private var orDivider: some View {
        HStack(spacing: 12) {
            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 1)
            Text("or")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 1)
        }
        .padding(.vertical, 2)
    }

    private var socialSignInPills: some View {
        VStack(spacing: 10) {
            // Continue with Apple (Liquid Glass capsule pill)
            Button {
                focusedField = nil
                Task {
                    _ = await authManager.signInWithApple()
                }
            } label: {
                HStack(spacing: 8) {
                    if authManager.activeSocialProvider == .apple {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "apple.logo")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    Text("Continue with Apple")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .disabled(authManager.isSubmitting)

            // Continue with Google (matched Liquid Glass capsule pill)
            Button {
                focusedField = nil
                Task {
                    _ = await authManager.signInWithGoogle()
                }
            } label: {
                HStack(spacing: 8) {
                    if authManager.activeSocialProvider == .google {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        googleBadge
                    }
                    Text("Continue with Google")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .disabled(authManager.isSubmitting)
        }
    }

    private var googleBadge: some View {
        ZStack {
            Circle()
                .fill(Color.white)
                .frame(width: 18, height: 18)
                .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
            Text("G")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(
                    LinearGradient(
                        colors: [.blue, .red, .yellow, .green],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
        .accessibilityHidden(true)
    }

    private func feedbackPill(message: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.footnote)
                .foregroundStyle(tint)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .liquidGlassCapsule(tint: tint.opacity(0.35), interactive: false)
    }

    private func submitEmailForm() {
        focusedField = nil
        Task {
            switch mode {
            case .signIn:
                _ = await authManager.signIn(email: email, password: password)
            case .signUp:
                _ = await authManager.signUp(
                    email: email,
                    password: password,
                    confirmPassword: confirmPassword,
                    displayName: displayName
                )
            }
        }
    }
}

struct PasswordResetSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthManager.self) private var authManager

    @State private var email: String

    init(initialEmail: String = "") {
        _email = State(initialValue: initialEmail)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Email", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.emailAddress)
                } header: {
                    Text("Account Email")
                } footer: {
                    Text("We'll email you a secure link to choose a new password.")
                }

                if let errorMessage = authManager.errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }

                if let statusMessage = authManager.statusMessage {
                    Section {
                        Label(statusMessage, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }

                Section {
                    Button {
                        Task {
                            _ = await authManager.sendPasswordReset(email: email)
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if authManager.isSubmitting {
                                ProgressView()
                            } else {
                                Text("Send Reset Link")
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                    }
                    .disabled(authManager.isSubmitting)
                }
            }
            .navigationTitle("Reset Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        authManager.clearMessages()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
