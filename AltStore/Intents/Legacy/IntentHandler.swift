//
//  IntentHandler.swift
//  AltStore
//
//  Created by Riley Testut on 7/6/20.
//  Copyright © 2020 Riley Testut. All rights reserved.
//

#if !os(tvOS)
@preconcurrency import UIKit
import Foundation

final class IntentHandler: NSObject, RefreshAllIntentHandling
{
    private typealias Response = RefreshAllIntentResponse
    private typealias Reply = (Response) -> Void

    // Accessed only on queue. Readiness, timeout and the real operation result are independent.
    private final class Session {
        var confirmation: Reply?
        var handle: Reply?
        var result: Response?
        var operation: BackgroundRefreshAppsOperation?
        var handedOff = false
    }
    private let queue = DispatchQueue(label: "io.sidestore.IntentHandler")
    private var sessions = [RefreshAllIntent: Session]()

    func confirm(intent: RefreshAllIntent, completion: @escaping (RefreshAllIntentResponse) -> Void)
    {
        queue.async {
            let session = self.session(for: intent)
            session.confirmation = completion
            if session.operation != nil || session.result != nil { self.sendReady(session) }
            self.queue.asyncAfter(deadline: .now() + 8) { self.sendReady(session) }
        }
    }

    func handle(intent: RefreshAllIntent, completion: @escaping (RefreshAllIntentResponse) -> Void)
    {
        queue.async {
            let session = self.session(for: intent)
            session.handle = completion
            if let result = session.result { self.finish(intent, session: session, response: result); return }
            self.queue.asyncAfter(deadline: .now() + 7) {
                guard self.sessions[intent] === session, let reply = session.handle else { return }
                session.handle = nil
                session.handedOff = true
                session.operation?.presentsFinishedNotification = true
                reply(Response(code: .inProgress, userActivity: nil))
            }
        }
    }

    private func session(for intent: RefreshAllIntent) -> Session
    {
        if let session = sessions[intent] { return session }
        let session = Session()
        sessions[intent] = session
        Task {
            do {
                try await DatabaseManager.shared.start()
                let context = DatabaseManager.shared.persistentContainer.newBackgroundContext()
                let appIDs = await context.perform { InstalledApp.fetchAppsForRefreshingAll(in: context).map(\.objectID) }
                self.queue.async {
                    self.sendReady(session)
                    do {
                        session.operation = try AppManager.shared.backgroundRefresh(appIDs, presentsNotifications: session.handedOff) { result in
                            let response: Response
                            do {
                                let results = try result.get()
                                for appResult in results.values { _ = try appResult.get() }
                                response = Response(code: .success, userActivity: nil)
                            } catch OperationError.noInstalledApps {
                                response = Response(code: .success, userActivity: nil)
                            } catch {
                                let error = error as NSError
                                response = .failure(localizedDescription: error.localizedFailureReason ?? error.localizedDescription)
                            }
                            self.queue.async { self.finish(intent, session: session, response: response) }
                        }
                    } catch {
                        self.finish(intent, session: session, response: .failure(localizedDescription: error.localizedDescription))
                    }
                }
            } catch {
                self.queue.async { self.finish(intent, session: session, response: .failure(localizedDescription: error.localizedDescription)) }
            }
        }
        return session
    }

    private func sendReady(_ session: Session) {
        guard let reply = session.confirmation else { return }
        session.confirmation = nil
        reply(Response(code: .ready, userActivity: nil))
    }

    private func finish(_ intent: RefreshAllIntent, session: Session, response: Response) {
        guard sessions[intent] === session else { return }
        sendReady(session)
        session.operation = nil
        if let reply = session.handle {
            session.handle = nil
            sessions[intent] = nil
            reply(response)
        } else if session.handedOff {
            sessions[intent] = nil
        } else {
            // Confirm may finish before handle; bound retention if Siri never delivers handle.
            session.result = response
            queue.asyncAfter(deadline: .now() + 60) { [weak self, weak session] in
                guard let self, let session, self.sessions[intent] === session else { return }
                self.sessions[intent] = nil
            }
        }
    }
}
#endif
