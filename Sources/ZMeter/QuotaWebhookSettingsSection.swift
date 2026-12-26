import SwiftUI
import ZMeterCore

enum WebhookValidationErrorKey: Hashable {
    case destination(UUID)
    case newDestination
}

/// Compact Keychain-backed Slack & JSON webhook configuration subsection embedded
/// inside `QuotaSettingsView.alertsSection`.
struct QuotaWebhookSettingsSection: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme

    let settings: QuotaDisplaySettings

    @State private var editingID: UUID?
    @State private var isAdding = false
    @State private var draftLabel = ""
    @State private var draftFormat: WebhookDestinationFormat = .slack
    @State private var draftProviderKey: String?
    @State private var draftURL = ""
    @State private var pendingClearURL = false
    @State private var pendingDeleteID: UUID?
    @State private var validationErrors: [WebhookValidationErrorKey: WebhookURLValidationError] = [:]

    var body: some View {
        let destinations = settings.webhookDestinations
        VStack(alignment: .leading, spacing: 6) {
            Divider()
                .opacity(0.45)
                .padding(.vertical, 2)

            headerRow

            if destinations.isEmpty, !isAdding {
                Text(L("Send alerts to Slack or JSON endpoints"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(destinations) { destination in
                destinationCard(destination)
            }

            if isAdding {
                addEditorCard
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("Webhooks"))
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
            Spacer(minLength: 6)
            Button {
                startAdding()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "plus")
                        .font(.system(size: 9, weight: .semibold))
                    Text(L("Add"))
                        .font(ZType.microMedium)
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3, cornerRadius: 999, baseOpacity: 0.10)
            )
            .disabled(isAdding)
            .opacity(isAdding ? 0.45 : 1.0)
        }
    }

    private var addEditorCard: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            Text(L("Add webhook"))
                .font(ZType.microSemibold)
                .foregroundStyle(.secondary)
            editorView(existingID: nil, hasSavedURL: false)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035), in: shape)
        .overlay {
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.09),
                lineWidth: 0.5
            )
        }
    }

    private func destinationCard(_ destination: WebhookDestination) -> some View {
        let isEditing = editingID == destination.id && !isAdding
        let isTesting = store.testingWebhookIDs.contains(destination.id)
        let hasURL = store.hasWebhookURL(for: destination.id)
        let isConfirmingDelete = pendingDeleteID == destination.id
        let cardError = validationErrors[.destination(destination.id)]
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        return VStack(alignment: .leading, spacing: 5) {
            destinationHeader(destination: destination, hasURL: hasURL)
            destinationActionsRow(
                destination: destination,
                isEditing: isEditing,
                isTesting: isTesting,
                hasURL: hasURL
            )
            if !isEditing, let cardError {
                WebhookValidationErrorRow(error: cardError)
            }
            if isConfirmingDelete {
                WebhookDeleteConfirmationStrip(
                    destinationTitle: destination.displayTitle(),
                    onCancel: { pendingDeleteID = nil },
                    onConfirm: { confirmDelete(destination) }
                )
            }
            if isEditing {
                editorView(existingID: destination.id, hasSavedURL: hasURL)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.03), in: shape)
        .overlay {
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.07),
                lineWidth: 0.5
            )
        }
    }

    private func destinationHeader(destination: WebhookDestination, hasURL: Bool) -> some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 5) {
                    Text(destination.displayTitle())
                        .font(ZType.captionMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    WebhookFormatBadge(format: destination.format)
                    Text(providerScopeTitle(for: destination.providerKey))
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                WebhookDeliveryStatusLine(
                    status: store.webhookDeliveryStatuses[destination.id],
                    hasURL: hasURL
                )
            }
            Spacer(minLength: 4)
            Toggle("", isOn: Binding(
                get: { destination.isEnabled },
                set: { store.setWebhookDestinationEnabled($0, id: destination.id) }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .fixedSize()
            .accessibilityLabel(
                String(format: L("Enable %@ webhook"), destination.displayTitle())
            )
        }
    }

    private func destinationActionsRow(
        destination: WebhookDestination,
        isEditing: Bool,
        isTesting: Bool,
        hasURL: Bool
    ) -> some View {
        let hasDraftURL = isEditing && !draftURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let effectiveHasSavedURL = hasURL && !(isEditing && pendingClearURL)
        let canSendTest = !isTesting && (effectiveHasSavedURL || hasDraftURL)

        return HStack(alignment: .center, spacing: 6) {
            Button {
                sendTest(for: destination, isEditing: isEditing)
            } label: {
                HStack(spacing: 3) {
                    if isTesting {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.7)
                    }
                    Text(isTesting ? L("Sending…") : L("Send test"))
                        .font(ZType.microMedium)
                        .foregroundStyle(.primary)
                }
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3, cornerRadius: 999, baseOpacity: 0.10)
            )
            .disabled(!canSendTest)
            .opacity(canSendTest ? 1.0 : 0.45)

            Button {
                if isEditing { cancelEditing() } else { startEditing(destination) }
            } label: {
                Text(isEditing ? L("Cancel") : L("Edit"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3, cornerRadius: 999, baseOpacity: 0.06)
            )

            Spacer(minLength: 4)

            Button {
                pendingDeleteID = pendingDeleteID == destination.id ? nil : destination.id
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 5, verticalPadding: 3, cornerRadius: 6, baseOpacity: 0.06)
            )
            .accessibilityLabel("\(L("Delete")) \(destination.displayTitle())")
        }
    }

    private func editorView(existingID: UUID?, hasSavedURL: Bool) -> some View {
        let errorKey: WebhookValidationErrorKey = existingID.map { .destination($0) } ?? .newDestination
        return QuotaWebhookEditorView(
            label: $draftLabel,
            format: $draftFormat,
            providerKey: $draftProviderKey,
            urlInput: $draftURL,
            validationError: validationErrors[errorKey],
            hasSavedURL: hasSavedURL,
            pendingClearURL: existingID != nil && pendingClearURL,
            scopeOptions: availableProviderScopes(),
            scopeTitle: providerScopeTitle(for: draftProviderKey),
            onSave: { saveDraft(existingID: existingID, hasSavedURL: hasSavedURL) },
            onClearURL: existingID.map { id in
                {
                    draftURL = ""
                    pendingClearURL = true
                    validationErrors.removeValue(forKey: .destination(id))
                }
            },
            onUndoClearURL: existingID.map { id in
                {
                    pendingClearURL = false
                    validationErrors.removeValue(forKey: .destination(id))
                }
            },
            onCancel: cancelEditing
        )
    }
}

private extension QuotaWebhookSettingsSection {
    func sendTest(for destination: WebhookDestination, isEditing: Bool) {
        let trimmed = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let draftDestination = WebhookDestination(
            id: destination.id,
            label: draftLabel,
            format: draftFormat,
            isEnabled: destination.isEnabled,
            providerKey: draftProviderKey
        )
        let allowFallback = !pendingClearURL
        Task { @MainActor in
            let error: WebhookURLValidationError? = if isEditing {
                await store.sendTestWebhook(
                    id: destination.id,
                    draftDestination: draftDestination,
                    draftURL: trimmed.isEmpty ? nil : trimmed,
                    allowSavedURLFallback: allowFallback
                )
            } else {
                await store.sendTestWebhook(id: destination.id)
            }
            validationErrors[.destination(destination.id)] = error
        }
    }

    func confirmDelete(_ destination: WebhookDestination) {
        if editingID == destination.id {
            cancelEditing()
        }
        pendingDeleteID = nil
        validationErrors.removeValue(forKey: .destination(destination.id))
        Task { @MainActor in
            await store.removeWebhookDestination(id: destination.id)
        }
    }

    func providerScopeTitle(for key: String?) -> String {
        guard let key, !key.isEmpty else { return L("All providers") }
        if let detected = store.quotas.first(where: { $0.canonicalKey == key }) {
            return detected.provider
        }
        return QuotaParser.displayName(forProvider: key)
    }

    func availableProviderScopes() -> [(key: String, name: String)] {
        var byKey: [String: String] = [:]
        for quota in store.quotas where !quota.canonicalKey.isEmpty {
            byKey[quota.canonicalKey] = quota.provider
        }
        for destination in settings.webhookDestinations {
            if let key = destination.providerKey, !key.isEmpty, byKey[key] == nil {
                byKey[key] = QuotaParser.displayName(forProvider: key)
            }
        }
        if let draftKey = draftProviderKey, !draftKey.isEmpty, byKey[draftKey] == nil {
            byKey[draftKey] = QuotaParser.displayName(forProvider: draftKey)
        }
        return byKey
            .map { (key: $0.key, name: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func startAdding() {
        editingID = nil
        isAdding = true
        draftLabel = ""
        draftFormat = .slack
        draftProviderKey = nil
        draftURL = ""
        pendingClearURL = false
        pendingDeleteID = nil
        validationErrors.removeValue(forKey: .newDestination)
    }

    func startEditing(_ destination: WebhookDestination) {
        isAdding = false
        editingID = destination.id
        draftLabel = destination.label
        draftFormat = destination.format
        draftProviderKey = destination.providerKey
        draftURL = ""
        pendingClearURL = false
        pendingDeleteID = nil
        validationErrors.removeValue(forKey: .destination(destination.id))
    }

    func cancelEditing() {
        if let editingID {
            validationErrors.removeValue(forKey: .destination(editingID))
        }
        if isAdding {
            validationErrors.removeValue(forKey: .newDestination)
        }
        isAdding = false
        editingID = nil
        draftURL = ""
        pendingClearURL = false
    }

    func saveDraft(existingID: UUID?, hasSavedURL: Bool) {
        let errorKey: WebhookValidationErrorKey = existingID.map { .destination($0) } ?? .newDestination
        let trimmedURL = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let isClearingSavedURL = existingID != nil && pendingClearURL && trimmedURL.isEmpty
        if !hasSavedURL, !isClearingSavedURL, trimmedURL.isEmpty {
            validationErrors[errorKey] = .empty
            return
        }
        let existingEnabled = existingID
            .flatMap { id in settings.webhookDestinations.first(where: { $0.id == id })?.isEnabled }
            ?? true
        let destination = WebhookDestination(
            id: existingID ?? UUID(),
            label: draftLabel,
            format: draftFormat,
            isEnabled: existingEnabled,
            providerKey: draftProviderKey
        )
        let rawURL = trimmedURL.isEmpty ? nil : trimmedURL
        Task { @MainActor in
            let error = await store.saveWebhookDestination(
                destination,
                rawURL: rawURL
            )
            validationErrors[errorKey] = error
            if error == nil {
                if let existingID, isClearingSavedURL {
                    await store.clearWebhookURL(id: existingID)
                }
                cancelEditing()
            }
        }
    }
}
