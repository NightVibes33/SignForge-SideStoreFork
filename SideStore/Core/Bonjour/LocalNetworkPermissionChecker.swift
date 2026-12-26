//
//  LocalNetworkPermissionChecker.swift
//  SideStore
//
//  Created by Magesh K on 04/07/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

@preconcurrency import UIKit
import Foundation

@MainActor
final class LocalNetworkPermissionChecker: NSObject {
    static let shared = LocalNetworkPermissionChecker()
    
    private var service: NetService?
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var timer: Timer?
    private var activeTicks = 0
    private var probeID: UUID?

    private override init() {
        super.init()
    }

    /// All callers await the same live probe and receive the permission result from the OS.
    func checkPermission() async -> Bool {
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }
                waiters[waiterID] = continuation
                guard service == nil else { return }
                startProbe()
            }
        } onCancel: {
            Task { @MainActor in self.cancelWaiter(waiterID) }
        }
    }

    /// Cancellation is per caller. A second live caller still owns the shared probe.
    private func cancelWaiter(_ id: UUID) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        if waiters.isEmpty { stopProbe() }
        waiter.resume(returning: false)
    }

    private func startProbe() {
        let id = UUID()
        probeID = id
        activeTicks = 0
        let probe = NetService(domain: "local.", type: "_altserver._tcp.", name: "LocalNetworkPrivacy", port: 1100)
        service = probe
        probe.delegate = self
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.probeID == id,
                      UIApplication.shared.applicationState == .active else { return }
                self.activeTicks += 1
                if self.activeTicks >= 2 {
                    self.finish(false)
                }
            }
        }
        probe.publish()
    }

    private func stopProbe() {
        timer?.invalidate()
        timer = nil
        probeID = nil
        service?.delegate = nil
        service?.stop()
        service = nil
    }

    private func finish(_ result: Bool) {
        stopProbe()
        let pending = waiters.values
        waiters.removeAll()
        pending.forEach { $0.resume(returning: result) }
    }

    /// Keep the exact sender alive across the actor hop. It is only compared by identity
    /// on the main actor, never inspected on the delegate's calling queue.
    private struct CallbackSender: @unchecked Sendable {
        let value: NetService
    }

    private nonisolated func complete(_ sender: NetService, with result: Bool) {
        let source = CallbackSender(value: sender)
        Task { @MainActor in
            guard self.service === source.value else { return }
            self.finish(result)
        }
    }
}

extension LocalNetworkPermissionChecker: NetServiceDelegate {
    nonisolated func netServiceDidPublish(_ sender: NetService) {
        complete(sender, with: true)
    }

    nonisolated func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        complete(sender, with: false)
    }
}
