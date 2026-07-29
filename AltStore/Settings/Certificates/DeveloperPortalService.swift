//
//  DeveloperPortalService.swift
//  AltStore
//
//  Created by Magesh K on 2026-06-29.
//  Copyright © 2026 SideStore. All rights reserved.
//

import UIKit
import AltSign
import AltStoreCore

struct DeveloperPortalService {
    static let shared = DeveloperPortalService()

    struct SigningBundle {
        let team: ALTTeam
        let certificate: ALTCertificate
        let profile: ALTProvisioningProfile
        let p12Data: Data
    }
    
    func authenticate(presentingViewController: UIViewController?) async throws -> (ALTTeam, ALTAppleAPISession) {
        try await withCheckedThrowingContinuation { continuation in
            AppManager.shared.authenticate(presentingViewController: presentingViewController, skipCertificateProvisioning: true) { result in
                switch result {
                case .success(let (team, _, session)):
                    continuation.resume(returning: (team, session))
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }
    func createSigningBundle(
        bundleIdentifier: String,
        appName: String,
        p12Password: String,
        presentingViewController: UIViewController?
    ) async throws -> SigningBundle {
        let (team, certificate, session) = try await authenticateForSigning(
            presentingViewController: presentingViewController
        )

        let appIDs = try await ALTAppleAPI.shared.fetchAppIDs(for: team, session: session)
        let appID: ALTAppID
        if let existing = appIDs.first(where: { $0.bundleIdentifier == bundleIdentifier }) {
            appID = existing
        } else {
            appID = try await ALTAppleAPI.shared.addAppID(
                withName: appName,
                bundleIdentifier: bundleIdentifier,
                team: team,
                session: session
            )
        }

        let profile = try await ALTAppleAPI.shared.fetchProvisioningProfile(
            for: appID,
            deviceType: [.iPhone, .iPad],
            team: team,
            session: session
        )

        guard let p12Data = certificate.encryptedP12Data(password: p12Password) else {
            throw NSError(
                domain: "SignForge",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The password-protected p12 could not be created."]
            )
        }

        return SigningBundle(team: team, certificate: certificate, profile: profile, p12Data: p12Data)
    }

    private func authenticateForSigning(
        presentingViewController: UIViewController?
    ) async throws -> (ALTTeam, ALTCertificate, ALTAppleAPISession) {
        try await withCheckedThrowingContinuation { continuation in
            AppManager.shared.authenticate(
                presentingViewController: presentingViewController,
                skipDeviceRegistration: false,
                skipCertificateProvisioning: false
            ) { result in
                switch result {
                case .success(let (team, certificate, session)):
                    guard let certificate else {
                        continuation.resume(throwing: NSError(
                            domain: "SignForge",
                            code: 2,
                            userInfo: [NSLocalizedDescriptionKey: "Apple did not return a signing certificate."]
                        ))
                        return
                    }
                    continuation.resume(returning: (team, certificate, session))
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    
    func fetchCertificates(team: ALTTeam, session: ALTAppleAPISession) async throws -> [ALTCertificate] {
        try await withCheckedThrowingContinuation { continuation in
            ALTAppleAPI.shared.fetchCertificates(for: team, session: session) { certs, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if let certs = certs {
                    continuation.resume(returning: certs)
                } else {
                    continuation.resume(returning: [])
                }
            }
        }
    }
    
    func createCertificate(machineName: String, team: ALTTeam, session: ALTAppleAPISession) async throws -> ALTCertificate {
        try await withCheckedThrowingContinuation { continuation in
            ALTAppleAPI.shared.addCertificate(machineName: machineName, to: team, session: session) { cert, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if let cert = cert {
                    continuation.resume(returning: cert)
                } else {
                    continuation.resume(throwing: NSError(domain: "SideStoreError", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to create certificate: no certificate returned."]))
                }
            }
        }
    }
    
    func revokeCertificate(_ certificate: ALTCertificate, team: ALTTeam, session: ALTAppleAPISession) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            ALTAppleAPI.shared.revoke(certificate, for: team, session: session) { success, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: success)
                }
            }
        }
    }
}
