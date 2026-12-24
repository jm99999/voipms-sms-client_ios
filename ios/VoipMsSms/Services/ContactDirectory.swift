import Contacts
import Foundation
import VoipMsCore

nonisolated struct ContactEntry: Identifiable, Hashable, Sendable {
    var name: String
    /// As VoIP.ms writes it.
    var number: String
    var label: String
    var id: String { "\(number)|\(name)" }
}

nonisolated struct ContactDirectory: Sendable {
    private(set) var entries: [ContactEntry] = []
    private(set) var names: [String: String] = [:]

    init(_ entries: [ContactEntry] = []) {
        self.entries = entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        names = Dictionary(entries.map { ($0.number, $0.name) }) { first, _ in first }
    }

    func title(for number: String) -> String { names[number] ?? PhoneNumber.formatted(number) }

    static var needsPermission: Bool { CNContactStore.authorizationStatus(for: .contacts) == .notDetermined }

    static func requestPermission() async {
        _ = try? await CNContactStore().requestAccess(for: .contacts)
    }

    /// Reads the device's contacts, or returns an empty directory without permission.
    @concurrent static func load() async -> ContactDirectory {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        guard status == .authorized || status == .limited else { return ContactDirectory() }
        var entries: [ContactEntry] = []
        let request = CNContactFetchRequest(keysToFetch: [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactOrganizationNameKey as CNKeyDescriptor, CNContactPhoneNumbersKey as CNKeyDescriptor,
        ])
        do {
            try CNContactStore().enumerateContacts(with: request) { contact, _ in
                let name = CNContactFormatter.string(from: contact, style: .fullName) ?? contact.organizationName
                guard !name.isEmpty else { return }
                for phone in contact.phoneNumbers {
                    guard let number = PhoneNumber.recipient(phone.value.stringValue) else { continue }
                    let label = phone.label.map { CNLabeledValue<CNPhoneNumber>.localizedString(forLabel: $0) } ?? ""
                    entries.append(ContactEntry(name: name, number: number, label: label))
                }
            }
        } catch {
            Log.error("Couldn't read contacts: \(error.localizedDescription)")
        }
        return ContactDirectory(entries)
    }
}
