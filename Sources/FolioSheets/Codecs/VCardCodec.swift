import Contacts
public import Foundation

/// vCard files as a table of contacts, and a table back to vCard, through the Contacts framework's vCard
/// serializer. It works on the file's bytes only: no address book access and no Contacts permission.
public nonisolated enum VCardCodec {
    public static let header = [
        "Name", "First name", "Last name", "Organization", "Job title", "Email", "Phone", "Address", "Birthday", "URL",
    ]

    public enum Failure: Error, LocalizedError {
        case unreadable(String)
        public var errorDescription: String? {
            switch self {
            case .unreadable(let why): "This vCard file can't be read: \(why)"
            }
        }
    }

    public static func read(_ data: Data) throws(Failure) -> Workbook {
        let contacts: [CNContact]
        do { contacts = try CNContactVCardSerialization.contacts(with: data) } catch { throw .unreadable(error.localizedDescription) }
        var rows = [header.map(TableSheet.text)]
        for c in contacts {
            func has(_ key: String) -> Bool { c.isKeyAvailable(key) }
            let name = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            let address =
                has(CNContactPostalAddressesKey)
                ? c.postalAddresses.first.map { CNPostalAddressFormatter.string(from: $0.value, style: .mailingAddress) } ?? "" : ""
            var birthday = ""
            if has(CNContactBirthdayKey), let b = c.birthday, let month = b.month, let day = b.day {
                birthday = b.year.map { String(format: "%04d-%02d-%02d", $0, month, day) } ?? String(format: "--%02d-%02d", month, day)
            }
            rows.append(
                [
                    name.isEmpty ? c.organizationName : name, c.givenName, c.familyName, c.organizationName, c.jobTitle,
                    has(CNContactEmailAddressesKey) ? c.emailAddresses.map { String($0.value) }.joined(separator: "; ") : "",
                    has(CNContactPhoneNumbersKey) ? c.phoneNumbers.map(\.value.stringValue).joined(separator: "; ") : "",
                    address, birthday, has(CNContactUrlAddressesKey) ? c.urlAddresses.map { String($0.value) }.joined(separator: "; ") : "",
                ].map(TableSheet.text))
        }
        return Workbook(sheets: [TableSheet.sheet(id: 0, name: "Contacts", rows: rows)])
    }

    /// vCard 3.0 from rows whose first row names the columns (Name, First name, Last name, Organization, Email,
    /// Phone…). Several emails or phones in one cell are separated by semicolons.
    public static func write(_ rows: [[String]]) throws(Failure) -> Data {
        let header = (rows.first ?? []).map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        func column(_ names: String...) -> Int? { header.firstIndex { names.contains($0) } }
        let name = column("name", "full name", "display name"), first = column("first name", "given name", "first")
        let last = column("last name", "family name", "surname", "last"), org = column("organization", "organisation", "company")
        let title = column("job title", "title"), email = column("email", "e-mail", "email address")
        let phone = column("phone", "telephone", "mobile", "phone number"), url = column("url", "website", "web")
        let note = column("note", "notes"), birthday = column("birthday", "birth date")

        var contacts: [CNContact] = []
        for row in rows.dropFirst() where !row.allSatisfy(\.isEmpty) {
            func value(_ c: Int?) -> String { c.flatMap { $0 < row.count ? row[$0] : nil }?.trimmingCharacters(in: .whitespaces) ?? "" }
            func list(_ c: Int?) -> [String] {
                value(c).split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
            let contact = CNMutableContact()
            contact.givenName = value(first)
            contact.familyName = value(last)
            if contact.givenName.isEmpty, contact.familyName.isEmpty, !value(name).isEmpty {
                var parts = value(name).split(separator: " ").map(String.init)
                contact.familyName = parts.count > 1 ? parts.removeLast() : ""
                contact.givenName = parts.joined(separator: " ")
            }
            contact.organizationName = value(org)
            contact.jobTitle = value(title)
            contact.emailAddresses = list(email).map { CNLabeledValue(label: CNLabelWork, value: $0 as NSString) }
            contact.phoneNumbers = list(phone).map {
                CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: $0))
            }
            contact.urlAddresses = list(url).map { CNLabeledValue(label: CNLabelURLAddressHomePage, value: $0 as NSString) }
            if !value(note).isEmpty { contact.note = value(note) }
            let b = value(birthday).split(separator: "-").compactMap { Int($0) }
            if b.count == 3 { contact.birthday = DateComponents(year: b[0], month: b[1], day: b[2]) }
            contacts.append(contact)
        }
        do { return try CNContactVCardSerialization.data(with: contacts) } catch { throw .unreadable(error.localizedDescription) }
    }
}
