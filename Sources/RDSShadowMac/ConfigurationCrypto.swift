import CommonCrypto
import CryptoKit
import Foundation

enum ConfigurationCryptoError: LocalizedError {
    case invalidFile
    case weakPassphrase
    case derivationFailed
    case encryptionFailed

    var errorDescription: String? {
        switch self {
        case .invalidFile: return "Файл конфигурации повреждён или имеет неизвестный формат."
        case .weakPassphrase: return "Парольная фраза должна содержать не менее 8 символов."
        case .derivationFailed: return "Не удалось подготовить ключ шифрования."
        case .encryptionFailed: return "Не удалось зашифровать или расшифровать конфигурацию. Проверьте парольную фразу."
        }
    }
}

enum ConfigurationCrypto {
    private static let magic = Data("RDSMCFG1".utf8)
    private static let saltLength = 16
    private static let rounds: UInt32 = 250_000

    static func encrypt(_ plaintext: Data, passphrase: String) throws -> Data {
        guard passphrase.count >= 8 else { throw ConfigurationCryptoError.weakPassphrase }
        let salt = Data((0..<saltLength).map { _ in UInt8.random(in: .min ... .max) })
        let key = try deriveKey(passphrase: passphrase, salt: salt)
        let sealed: AES.GCM.SealedBox
        do {
            sealed = try AES.GCM.seal(plaintext, using: key)
        } catch {
            throw ConfigurationCryptoError.encryptionFailed
        }
        guard let combined = sealed.combined else { throw ConfigurationCryptoError.encryptionFailed }
        return magic + salt + combined
    }

    static func decrypt(_ encrypted: Data, passphrase: String) throws -> Data {
        guard passphrase.count >= 8,
              encrypted.count > magic.count + saltLength,
              encrypted.prefix(magic.count) == magic else {
            throw ConfigurationCryptoError.invalidFile
        }
        let saltStart = magic.count
        let salt = encrypted.subdata(in: saltStart..<(saltStart + saltLength))
        let combined = encrypted.suffix(from: saltStart + saltLength)
        let key = try deriveKey(passphrase: passphrase, salt: salt)
        do {
            let box = try AES.GCM.SealedBox(combined: Data(combined))
            return try AES.GCM.open(box, using: key)
        } catch {
            throw ConfigurationCryptoError.encryptionFailed
        }
    }

    private static func deriveKey(passphrase: String, salt: Data) throws -> SymmetricKey {
        let passwordBytes = Array(passphrase.utf8)
        let saltBytes = Array(salt)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = passwordBytes.withUnsafeBufferPointer { passwordBuffer in
            saltBytes.withUnsafeBufferPointer { saltBuffer in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    UnsafeRawPointer(passwordBuffer.baseAddress!).assumingMemoryBound(to: Int8.self),
                    passwordBuffer.count,
                    saltBuffer.baseAddress!,
                    saltBuffer.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    rounds,
                    &derived,
                    derived.count
                )
            }
        }
        guard status == kCCSuccess else { throw ConfigurationCryptoError.derivationFailed }
        return SymmetricKey(data: Data(derived))
    }
}
