#!/usr/bin/env swift
import CryptoKit
import Foundation

// Signs a Sparkle 2 release archive with a 32-byte raw Ed25519 seed (base64 in SPARKLE_EDDSA_PRIVATE_KEY).
// Verifies the derived public key against optional EXPECTED_PUBLIC_KEY and prints the base64 edSignature.

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: sign_sparkle.swift <archive-path>\n", stderr)
    exit(1)
}

guard let rawKeyB64 = ProcessInfo.processInfo.environment["SPARKLE_EDDSA_PRIVATE_KEY"]?
    .trimmingCharacters(in: .whitespacesAndNewlines),
    !rawKeyB64.isEmpty,
    let seed = Data(base64Encoded: rawKeyB64),
    seed.count == 32
else {
    fputs("SPARKLE_EDDSA_PRIVATE_KEY must be a base64-encoded 32-byte Ed25519 seed.\n", stderr)
    exit(1)
}

let archiveURL = URL(fileURLWithPath: CommandLine.arguments[1])
let archiveData = try Data(contentsOf: archiveURL)
let privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
let publicKey = privateKey.publicKey
let publicKeyB64 = publicKey.rawRepresentation.base64EncodedString()

if let expectedPub = ProcessInfo.processInfo.environment["EXPECTED_PUBLIC_KEY"]?
    .trimmingCharacters(in: .whitespacesAndNewlines),
   !expectedPub.isEmpty,
   expectedPub != publicKeyB64
{
    fputs("Derived Ed25519 public key (\(publicKeyB64)) does not match EXPECTED_PUBLIC_KEY (\(expectedPub)).\n", stderr)
    exit(1)
}

let signature = try privateKey.signature(for: archiveData)
guard publicKey.isValidSignature(signature, for: archiveData) else {
    fputs("Ed25519 signature self-verification failed.\n", stderr)
    exit(1)
}

print(signature.base64EncodedString())
