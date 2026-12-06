import SwiftUI

enum PasscodeMode: Identifiable {
    case unlockApp
    case unlockFolder(URL, onSuccess: () -> Void)
    case createNew(enableAppLock: Bool, onComplete: () -> Void)

    var id: String {
        switch self {
        case .unlockApp: return "unlock_app"
        case .unlockFolder(let url, _): return "unlock_folder_\(url.path)"
        case .createNew: return "create_new"
        }
    }
}

struct PasscodeLockView: View {
    @EnvironmentObject private var security: SecurityManager
    @Environment(\.dismiss) private var dismiss

    let mode: PasscodeMode

    @State private var enteredDigits: String = ""
    @State private var firstDraftPin: String?
    @State private var errorMessage: String?
    @State private var shakeTrigger: CGFloat = 0

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 20), count: 3)

    var body: some View {
        ZStack {
            CrimsonTheme.backgroundPrimary.ignoresSafeArea()

            VStack(spacing: 28) {
                if !isFullAppLock {
                    HStack {
                        Button("إلغاء") { dismiss() }
                            .foregroundStyle(CrimsonTheme.metallicSilver)
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                }

                Spacer()

                ZStack {
                    Circle()
                        .fill(CrimsonTheme.crimsonGradient)
                        .frame(width: 78, height: 78)
                        .shadow(color: CrimsonTheme.crimsonPrimary.opacity(0.6), radius: 14)
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white)
                }

                VStack(spacing: 8) {
                    Text(headerTitle)
                        .font(.title3.bold())
                        .foregroundStyle(.white)

                    Text(subtitleText)
                        .font(.footnote)
                        .foregroundStyle(CrimsonTheme.metallicSilver)
                        .multilineTextAlignment(.center)
                }

                // 4-dot indicator
                HStack(spacing: 18) {
                    ForEach(0..<4, id: \.self) { index in
                        Circle()
                            .fill(index < enteredDigits.count ? CrimsonTheme.crimsonGlow : CrimsonTheme.elevatedSurface)
                            .frame(width: 16, height: 16)
                            .overlay(
                                Circle()
                                    .stroke(CrimsonTheme.metallicStroke, lineWidth: 1)
                            )
                    }
                }
                .modifier(ShakeEffect(animatableData: shakeTrigger))

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption.bold())
                        .foregroundStyle(CrimsonTheme.crimsonGlow)
                }

                Spacer()

                // Numeric Keypad (LTR layout so digits appear standard 1-2-3)
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(["1", "2", "3", "4", "5", "6", "7", "8", "9"], id: \.self) { digit in
                        keypadButton(label: digit) {
                            appendDigit(digit)
                        }
                    }

                    if canUseBiometrics {
                        Button {
                            triggerBiometricAuth()
                        } label: {
                            Image(systemName: "faceid")
                                .font(.title2.bold())
                                .foregroundStyle(CrimsonTheme.crimsonGlow)
                                .frame(width: 72, height: 72)
                                .background(Circle().fill(CrimsonTheme.cardBackground))
                                .overlay(Circle().stroke(CrimsonTheme.metallicStroke, lineWidth: 1))
                        }
                    } else {
                        Color.clear.frame(width: 72, height: 72)
                    }

                    keypadButton(label: "0") {
                        appendDigit("0")
                    }

                    Button {
                        if !enteredDigits.isEmpty {
                            enteredDigits.removeLast()
                        }
                    } label: {
                        Image(systemName: "delete.left.fill")
                            .font(.title3)
                            .foregroundStyle(CrimsonTheme.metallicSilver)
                            .frame(width: 72, height: 72)
                    }
                }
                .environment(\.layoutDirection, .leftToRight)
                .padding(.horizontal, 36)
                .padding(.bottom, 34)
            }
        }
        .onAppear {
            if canUseBiometrics {
                triggerBiometricAuth()
            }
        }
    }

    private var isFullAppLock: Bool {
        if case .unlockApp = mode { return true }
        return false
    }

    private var canUseBiometrics: Bool {
        switch mode {
        case .unlockApp, .unlockFolder:
            return security.isBiometricsEnabled
        case .createNew:
            return false
        }
    }

    private var headerTitle: String {
        switch mode {
        case .unlockApp:
            return "التطبيق مقفل"
        case .unlockFolder(let url, _):
            return "فتح مجلد «\(url.lastPathComponent)»"
        case .createNew:
            return firstDraftPin == nil ? "تعيين رمز سري جديد" : "تأكيد الرمز السري"
        }
    }

    private var subtitleText: String {
        switch mode {
        case .unlockApp:
            return "أدخل الرمز السري المكون من 4 أرقام أو استخدم Face ID للمتابعة"
        case .unlockFolder:
            return "هذا المجلد محمي برمز سري وبصمة الوجه"
        case .createNew:
            return firstDraftPin == nil ? "اختر رمزاً مكوناً من 4 أرقام لحماية ملفاتك" : "أعد إدخال نفس الرمز للتأكيد"
        }
    }

    private func keypadButton(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.title.bold())
                .foregroundStyle(.white)
                .frame(width: 72, height: 72)
                .background(Circle().fill(CrimsonTheme.cardBackground))
                .overlay(Circle().stroke(CrimsonTheme.metallicStroke, lineWidth: 1))
        }
    }

    private func appendDigit(_ digit: String) {
        guard enteredDigits.count < 4 else { return }
        errorMessage = nil
        enteredDigits.append(digit)
        if enteredDigits.count == 4 {
            evaluateEnteredPin()
        }
    }

    private func evaluateEnteredPin() {
        switch mode {
        case .unlockApp:
            if security.unlockApp(withPin: enteredDigits) {
                enteredDigits = ""
            } else {
                triggerFailure("الرمز السري غير صحيح")
            }

        case .unlockFolder(_, let onSuccess):
            if security.verifyPasscode(enteredDigits) {
                enteredDigits = ""
                dismiss()
                onSuccess()
            } else {
                triggerFailure("الرمز السري غير صحيح")
            }

        case .createNew(let enableAppLock, let onComplete):
            if let draft = firstDraftPin {
                if draft == enteredDigits {
                    security.setPasscode(enteredDigits, enableAppLock: enableAppLock)
                    dismiss()
                    onComplete()
                } else {
                    firstDraftPin = nil
                    triggerFailure("الرمزان غير متطابقين، حاول مرة أخرى")
                }
            } else {
                firstDraftPin = enteredDigits
                enteredDigits = ""
            }
        }
    }

    private func triggerFailure(_ message: String) {
        errorMessage = message
        withAnimation(.default) {
            shakeTrigger += 1
        }
        enteredDigits = ""
    }

    private func triggerBiometricAuth() {
        Task {
            let ok = await security.authenticateWithBiometrics()
            guard ok else { return }
            switch mode {
            case .unlockApp:
                security.isAppUnlocked = true
            case .unlockFolder(_, let onSuccess):
                dismiss()
                onSuccess()
            case .createNew:
                break
            }
        }
    }
}

private struct ShakeEffect: GeometryEffect {
    var amount: CGFloat = 10
    var shakesPerUnit = 3
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(
            CGAffineTransform(
                translationX: amount * sin(animatableData * .pi * CGFloat(shakesPerUnit)),
                y: 0
            )
        )
    }
}
