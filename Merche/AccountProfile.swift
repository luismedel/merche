import Foundation
#if canImport(ImageIO)
#if canImport(ImageIO)
import ImageIO
#endif

/// A decoded account photo, ready to display.
typealias AccountPhoto = CGImage
#else
/// The encoded account photo. The Linux interface decodes it.
typealias AccountPhoto = Data
#endif

typealias AccountFields = [String: JSONValue]

struct SessionData {
    let expiresAt: Date?
    let refreshable: Bool
    let permissions: String?
    let subject: String?
    let identity: AccountFields

    // Accept only direct TLS responses from the token endpoint without redirects
    // (OpenID Connect Core 3.1.3.7). Never interpret the access token as a profile.
    static func exchangeIdentity(_ data: Data, clientID: String, now: Date = Date()) -> AccountFields {
        struct Response: Decodable { let id_token: String }
        guard let token = try? JSONDecoder().decode(Response.self, from: data).id_token,
              token.utf8.count <= 64 * 1024 else { return [:] }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        func decode(_ part: Substring) -> Data? {
            var s = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            s += String(repeating: "=", count: (4 - s.count % 4) % 4)
            return Data(base64Encoded: s)
        }
        guard parts.count == 3, let header = decode(parts[0]),
              let algorithm = (try? JSONDecoder().decode(AccountFields.self, from: header))?["alg"]?.text,
              ["RS256", "RS384", "RS512", "PS256", "PS384", "PS512", "ES256", "ES384", "ES512"].contains(algorithm),
              decode(parts[2])?.isEmpty == false,
              let payload = decode(parts[1]), let fields = try? JSONDecoder().decode(AccountFields.self, from: payload),
              fields["iss"]?.text == "https://id.mercedes-benz.com",
              fields["aud"] == .string(clientID) || fields["aud"] == .array([.string(clientID)]),
              fields["azp"] == nil || fields["azp"]?.text == clientID,
              let exp = fields["exp"]?.number, exp > now.timeIntervalSince1970,
              let iat = fields["iat"]?.number, iat <= now.timeIntervalSince1970 + 60, iat < exp,
              fields["sub"]?.trimmedText != nil else { return [:] }
        return AccountProfile.openIDFields(fields)
    }
}

struct AccountDetail {
    let title: String
    let text: String
    init(_ title: String, _ text: String) {
        self.title = title
        self.text = text
    }
}

struct AccountAgreement {
    let title: String
    let text: String
    let link: URL?

    init(_ title: String, _ text: String, href: String? = nil) {
        self.title = title
        self.text = text
        if let href, let url = URL(string: href, encodingInvalidCharacters: false),
           url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
           url.user == nil, url.password == nil, url.port == nil || url.port == 443 {
            link = url
        } else {
            link = nil
        }
    }

    func matches(with search: String) -> Bool {
        search.isEmpty || title.localizedStandardContains(search) || text.localizedStandardContains(search)
    }
}

struct AccountProfile {
    var user: AccountFields = [:]
    var identity: AccountFields = [:]

    // Display only known profile fields, including nested address and preference
    // properties. Keep raw profile JSON out of the UI.
    static func userFields(_ fields: AccountFields) -> AccountFields {
        let keys: Set<String> = [
            "accountCountryCode", "accountIdentifier", "accountVerified", "birthday", "ciamId", "createdAt",
            "createdBy", "email", "firstName", "isEmailVerified", "isMobileVerified", "landlinePhone",
            "lastName1", "lastName2", "middleInitial", "mobilePhoneNumber", "namePrefix", "nickname",
            "preferredLanguageCode", "salutationCode", "taxNumber", "title", "updatedAt", "userPinUpdatedAt"
        ]
        var result = fields.filter { keys.contains($0.key) && text($0.value) != nil }
        if let status = fields["userPinStatus"]?.text, pinStatuses[status] != nil {
            result["userPinStatus"] = .string(status)
        }
        let groups = [
            "adaptionValues": ["alias", "bodyHeight", "preAdjustment"],
            "address": ["addressLine1", "addressLine2", "addressLine3", "streetType", "street", "houseNo",
                        "houseName", "floorNo", "doorNo", "postOfficeBox", "zipCode", "city", "province", "state", "countryCode"],
            "communicationPreference": ["contactedByEmail", "contactedByPhone", "contactedBySms", "contactedByLetter"],
            "unitPreferences": ["clockHours", "speedDistance", "temperature", "tirePressure", "userLengthUnit",
                                "consumptionCo", "consumptionEv", "consumptionGas"]
        ]
        for (group, allowedValues) in groups {
            guard let object = fields[group]?.object else { continue }
            var values = object.filter { allowedValues.contains($0.key) && text($0.value) != nil }
            if group == "unitPreferences", case let .array(options) = object["relevantConsumptionUnitOptions"] {
                values["relevantConsumptionUnitOptions"] = .array(options.filter { $0.trimmedText != nil })
            }
            if !values.isEmpty { result[group] = .map(values) }
        }
        if case let .array(lines) = fields["addressLines"] {
            result["addressLines"] = .array(lines.filter { $0.trimmedText != nil })
        }
        return result
    }

    static func openIDFields(_ fields: AccountFields) -> AccountFields {
        let allowed: Set<String> = [
            "sub", "ciam-uid", "name", "given_name", "family_name", "middle_name", "nickname",
            "preferred_username", "email", "email_verified", "phone_number", "phone_number_verified",
            "locale", "country", "birthdate", "gender", "zoneinfo", "updated_at", "company-id",
            "known_user", "auth_time", "acr"
        ]
        var result = fields.filter { allowed.contains($0.key) && text($0.value) != nil }
        if let address = fields["address"]?.object {
            let keys = ["formatted", "street_address", "postal_code", "locality", "region", "country"]
            result["address"] = .map(address.filter { keys.contains($0.key) && $0.value.trimmedText != nil })
        }
        return result
    }

    private static let pinStatuses = ["LOCKED": "Bloqueado", "SET": "Configurado", "NOT_SET": "Sin configurar", "UNKNOWN": "Desconocido"]
    static func formattedDate(_ date: Date) -> String {
        date.formatted(.dateTime.locale(Language.current.locale).day().month(.abbreviated).year().hour().minute().second())
    }

    static func text(_ value: JSONValue?) -> String? {
        switch value {
        case .string: return value?.trimmedText
        case .int, .decimal, .bool: return value?.summary
        default: return nil
        }
    }

    private static func array(_ value: JSONValue?, separator: String) -> String? {
        guard case let .array(items) = value else { return nil }
        let texts = items.compactMap(\.trimmedText)
        return texts.isEmpty ? nil : texts.joined(separator: separator)
    }

    private static func serviceDate(_ value: JSONValue?) -> String? {
        if let seconds = value?.number {
            guard abs(seconds) < 1e15 else { return nil }
            return formattedDate(Date(timeIntervalSince1970: abs(seconds) > 1e11 ? seconds / 1000 : seconds))
        }
        guard let text = value?.trimmedText else { return nil }
        if let timestamp = try? Date(text, strategy: .iso8601) { return formattedDate(timestamp) }
        if let timestamp = try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true)) { return formattedDate(timestamp) }
        return text
    }

    private var birthDate: String? {
        guard let text = itemValue("birthday", "birthdate") else { return nil }
        let parts = text.split(separator: "-")
        guard parts.map(\.count) == [4, 2, 2], parts.allSatisfy({ Int($0) != nil }) else { return text }
        return parts.reversed().joined(separator: "/")
    }

    private static func rows(_ values: [(String, String?)]) -> [AccountDetail] {
        values.compactMap { title, text in text.map { AccountDetail(tr(title), $0) } }
    }

    private static func fields(_ object: AccountFields?, _ keys: [(String, String)]) -> [AccountDetail] {
        rows(keys.map { ($0.1, text(object?[$0.0])) })
    }

    private func itemValue(_ key: String, _ alternative: String? = nil) -> String? {
        Self.text(user[key]) ?? alternative.flatMap { Self.text(identity[$0]) }
    }

    var name: String? {
        let parts = ["firstName", "middleInitial", "lastName1", "lastName2"].compactMap { itemValue($0) }
        if !parts.isEmpty { return parts.joined(separator: " ") }
        if let name = identity["name"]?.trimmedText { return name }
        let otherItems = ["given_name", "middle_name", "family_name"].compactMap { identity[$0]?.trimmedText }
        return otherItems.isEmpty ? nil : otherItems.joined(separator: " ")
    }

    var contact: [AccountDetail] {
        let country = itemValue("accountCountryCode", "country")
        let language = itemValue("preferredLanguageCode", "locale")
        return Self.rows([
            ("Correo", itemValue("email", "email")), ("Móvil", itemValue("mobilePhoneNumber", "phone_number")),
            ("Teléfono fijo", itemValue("landlinePhone")),
            ("País de la cuenta", country.map { Language.current.locale.localizedString(forRegionCode: $0.uppercased()) ?? $0 }),
            ("Idioma", language.map { Language.current.locale.localizedString(forIdentifier: $0) ?? $0 })
        ])
    }

    var person: [AccountDetail] {
        Self.rows([
            ("Nombre", itemValue("firstName", "given_name")), ("Inicial", itemValue("middleInitial", "middle_name")),
            ("Primer apellido", itemValue("lastName1", "family_name")), ("Segundo apellido", itemValue("lastName2")),
            ("Apodo", itemValue("nickname", "nickname")), ("Usuario", identity["preferred_username"]?.trimmedText),
            ("Nacimiento", birthDate), ("Tratamiento", itemValue("salutationCode")),
            ("Prefijo", itemValue("namePrefix")), ("Título", itemValue("title")),
            ("Género", identity["gender"]?.trimmedText), ("Zona horaria", identity["zoneinfo"]?.trimmedText)
        ])
    }

    var address: [AccountDetail] {
        let address = user["address"]?.object
        let complete = Self.array(user["addressLines"], separator: "\n")
        var rows = Self.rows([("Dirección", complete)])
        rows += Self.fields(address, [
            ("addressLine1", "Dirección 1"), ("addressLine2", "Dirección 2"), ("addressLine3", "Dirección 3"),
            ("streetType", "Tipo de vía"), ("street", "Calle"), ("houseNo", "Número"),
            ("houseName", "Edificio"), ("floorNo", "Planta"), ("doorNo", "Puerta"), ("postOfficeBox", "Apartado"),
            ("zipCode", "Código postal"), ("city", "Localidad"), ("province", "Provincia"),
            ("state", "Región"), ("countryCode", "País")
        ])
        if rows.isEmpty {
            return Self.fields(identity["address"]?.object, [
                ("formatted", "Dirección"), ("street_address", "Calle"), ("postal_code", "Código postal"),
                ("locality", "Localidad"), ("region", "Región"), ("country", "País")
            ])
        }
        return rows
    }

    var identification: [AccountDetail] {
        let types = ["EMAIL": tr("Correo"), "EMAIL_AND_MOBILE": tr("Correo y móvil"), "MOBILE": tr("Móvil")]
        let ciam = itemValue("ciamId", "ciam-uid")
        let subject = identity["sub"]?.trimmedText
        let sameEmail = user["email"] == nil || user["email"] == identity["email"]
        let sameMobile = user["mobilePhoneNumber"] == nil || user["mobilePhoneNumber"] == identity["phone_number"]
        return Self.rows([
            ("ID Mercedes me", ciam), ("ID OpenID", subject == ciam ? nil : subject),
            ("ID de empresa", identity["company-id"]?.trimmedText),
            ("Acceso con", itemValue("accountIdentifier").map { types[$0] ?? $0 }),
            ("Cuenta verificada", itemValue("accountVerified")),
            ("Correo verificado", itemValue("isEmailVerified", sameEmail ? "email_verified" : nil)),
            ("Móvil verificado", itemValue("isMobileVerified", sameMobile ? "phone_number_verified" : nil)),
            ("Estado del PIN", itemValue("userPinStatus").flatMap { Self.pinStatuses[$0].map(tr) }),
            ("Cambio de PIN", Self.serviceDate(user["userPinUpdatedAt"])),
            ("Alta", Self.serviceDate(user["createdAt"])), ("Creada por", itemValue("createdBy")),
            ("Actualización", Self.serviceDate(user["updatedAt"] ?? identity["updated_at"])),
            ("Autenticación", Self.serviceDate(identity["auth_time"])),
            ("Nivel de acceso", Self.text(identity["acr"])),
            ("Usuario conocido", Self.text(identity["known_user"]))
        ])
    }

    var communications: [AccountDetail] {
        Self.fields(user["communicationPreference"]?.object, [
            ("contactedByEmail", "Correo electrónico"), ("contactedByPhone", "Teléfono"),
            ("contactedBySms", "SMS"), ("contactedByLetter", "Correo postal")
        ])
    }

    var preferences: [AccountDetail] {
        let units = user["unitPreferences"]?.object
        let options = Self.array(units?["relevantConsumptionUnitOptions"], separator: " · ")
        return Self.fields(units, [
            ("clockHours", "Reloj"), ("speedDistance", "Velocidad y distancia"), ("temperature", "Temperatura"),
            ("tirePressure", "Presión"), ("userLengthUnit", "Unidad de longitud"), ("consumptionCo", "Combustible"),
            ("consumptionEv", "Electricidad"), ("consumptionGas", "Gas")
        ]) + Self.rows([("Tipos de consumo", options)]) + Self.fields(user["adaptionValues"]?.object, [
            ("alias", "Alias del conductor"), ("bodyHeight", "Estatura"), ("preAdjustment", "Preajuste")
        ])
    }

    static func permissions(_ vehicle: Vehicle) -> [AccountDetail] {
        let c = vehicle.fields
        func status(_ key: String) -> String? {
            text(c[key]).map { Vehicle.enumerations[$0].map(tr) ?? $0 }
        }
        return rows([
            ("Matrícula", vehicle.licensePlate), ("Serie", c["carline"]?.trimmedText),
            ("Variante", vehicle.model.code == vehicle.name ? nil : vehicle.model.code),
            ("VIN", vehicle.vin), ("FIN", vehicle.fin),
            ("Titular", text(c["isOwner"])), ("Autorización", status("authorizationType")),
            ("Nivel de confianza", text(c["trustLevel"])), ("Acceso temporal", text(c["isTemporarilyAccessible"])),
            ("Acceso hasta", serviceDate(c["accessibleUntil"])), ("Recibe códigos VAC", text(c["canReceiveVAC"])),
            ("Control del perfil", status("normalizedProfileControlSupport")),
            ("Sincronización", status("profileSyncSupport")), ("Apps multimedia", text(c["supportsHeadUnitApps"]))
        ])
    }

    static func agreements(_ response: AccountFields) -> [AccountAgreement] {
        var rows: [AccountAgreement] = []
        let states = ["ACCEPTED": tr("Aceptado"), "REJECTED": tr("Rechazado"), "UNSEEN_VIA_RISINGSTARS": tr("Sin revisar"),
                      "NOT_ACCEPTED": tr("Sin aceptar"), "PENDING": tr("Pendiente")]
        func add(_ documents: JSONValue?) {
            guard case let .array(array) = documents else { return }
            for case let .map(doc) in array {
                guard let title = ["displayName", "titleText", "title", "termsId", "documentId", "id", "usageType"]
                    .compactMap({ doc[$0]?.trimmedText }).first else { continue }
                let status = doc["acceptanceState"]?.trimmedText.map { states[$0] ?? $0 } ?? text(doc["agreed"])
                let version = text(doc["version"]).map { "v" + $0 }
                let detail = [status ?? tr("Estado no disponible"), version, serviceDate(doc["timeOfAcceptance"])].compactMap { $0 }
                let agreement = AccountAgreement(title, detail.joined(separator: " · "), href: doc["href"]?.trimmedText)
                if status != nil || agreement.link != nil { rows.append(agreement) }
            }
        }
        for key in ["CODO", "CUSTOM", "LDSSO", "SOE"] { add(response[key]) }
        add(response["NATCON"]?.object?["documents"])
        if let toas = response["TOAS"]?.object {
            add(toas["documents"])
            for key in ["captions", "checkboxes"] {
                guard case let .array(groups) = toas[key] else { continue }
                for group in groups { add(group.object?["texts"]) }
            }
        }
        add(response["ONEDOC"]?.object?["dataUsageScopes"])
        add(response["ONEDOC"]?.object?["usageChannels"])
        return rows
    }
}

enum AccountResource: String, CaseIterable {
    case profile = "Perfil", photo = "Foto", agreements = "Acuerdos", openID = "OpenID"

    func address(base: URL) -> URL {
        switch self {
        case .profile: base.appending(path: "v1/user")
        case .photo: base.appending(path: "v1/user/profilepicture")
        case .agreements: Self.agreementsURL(base: base)
        case .openID: URL(string: "https://id.mercedes-benz.com/idp/userinfo.openid")!
        }
    }

    static func agreementsURL(base: URL, group: String? = nil) -> URL {
        var parameters: [URLQueryItem] = []
        if group == nil || group == "CODO" {
            parameters.append(URLQueryItem(name: "returnOnlyNewCodoDocuments", value: "false"))
        }
        if let group { parameters.append(URLQueryItem(name: "subsystem", value: group)) }
        return base.appending(path: "v2/user/agreements").appending(queryItems: parameters)
    }

    static func readFields(_ data: Data) throws -> AccountFields {
        guard data.count <= 2 * 1024 * 1024,
              let fields = try? JSONDecoder().decode(AccountFields.self, from: data) else { throw AppError.formatError }
        return fields
    }

    func parse(_ data: Data, subject: String?, partial: Bool = false) throws -> AccountSection {
        if self == .photo {
            #if canImport(ImageIO)
            guard data.count <= 8 * 1024 * 1024, let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetStatus(source) == .statusComplete,
                  let photo = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 160
                  ] as CFDictionary) else { throw AppError.formatError }
            return .photo(photo)
            #else
            guard data.count <= 8 * 1024 * 1024, PixelBuffer(data) != nil else { throw AppError.formatError }
            return .photo(data)
            #endif
        }
        let fields = try Self.readFields(data)
        switch self {
        case .profile: return .profile(AccountProfile.userFields(fields))
        case .agreements:
            let errors: Bool
            if case let .array(array) = fields["errors"] { errors = !array.isEmpty }
            else { errors = false }
            return .agreements(AccountProfile.agreements(fields), partial: partial || errors)
        case .openID:
            guard let subject, !subject.isEmpty, fields["sub"]?.text == subject else { throw AppError.formatError }
            return .openID(AccountProfile.openIDFields(fields))
        case .photo: throw AppError.formatError
        }
    }
}

enum AccountSection {
    case session(SessionData)
    case profile(AccountFields)
    case photo(AccountPhoto)
    case agreements([AccountAgreement], partial: Bool)
    case openID(AccountFields)
    case failure(AccountResource, String)

    static func error(_ resource: AccountResource, _ error: Error) -> Self {
        let message: String
        switch error {
        case AppError.http(401), AppError.http(403): message = tr("Sin permiso para consultar este dato.")
        case AppError.http(let code): message = tr("Mercedes me respondió con HTTP %@.", code)
        case AppError.formatError: message = tr("No se pudo validar la respuesta.")
        case IdentityError.expired: message = tr("La sesión ha caducado.")
        case is URLError: message = tr("No se pudo conectar con Mercedes me.")
        default: message = tr("No se pudo completar la consulta.")
        }
        return .failure(resource, message)
    }
}

struct AccountInfo {
    var session: SessionData?
    var profile = AccountProfile()
    var photo: AccountPhoto?
    var agreements: [AccountAgreement] = []
    var failures: [AccountResource: String] = [:]

    mutating func receive(_ part: AccountSection) {
        switch part {
        case .session(let data):
            session = data
            var identity = data.identity
            if let subject = data.subject { identity["sub"] = .string(subject) }
            profile.identity.merge(identity) { previous, _ in previous }
        case .profile(let user): profile.user = user
        case .openID(let fields): profile.identity.merge(fields) { _, newValue in newValue }
        case .photo(let image): photo = image
        case .agreements(let rows, let partial):
            agreements = rows
            failures[.agreements] = partial ? tr("Mercedes me ha devuelto información incompleta.") : nil
        case .failure(let resource, let reason): failures[resource] = reason
        }
    }
}
