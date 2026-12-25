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

    // Session state lives on queue. Confirmation is read-only: Siri may cancel it.
    private final class Session {
        var replies: [Reply] = []
        var operation: BackgroundRefreshAppsOperation?
        var handedOff = false
    }
    private let queue = DispatchQueue(label: "io.sidestore.IntentHandler")
    private var sessions = [RefreshAllIntent: Session]()

    func confirm(intent: RefreshAllIntent, completion: @escaping (RefreshAllIntentResponse) -> Void)
    {
        completion(Response(code: .ready, userActivity: nil))
    }

    func handle(intent: RefreshAllIntent, completion: @escaping (RefreshAllIntentResponse) -> Void)
    {
        queue.async {
            if let session = self.sessions[intent] {
                if session.handedOff {
                    completion(Response(code: .inProgress, userActivity: nil))
                } else {
                    session.replies.append(completion)
                }
                return
            }
            let session = self.session(for: intent)
            session.replies.append(completion)
            self.queue.asyncAfter(deadline: .now() + 7) {
                guard self.sessions[intent] === session, !session.handedOff else { return }
                session.handedOff = true
                session.operation?.presentsFinishedNotification = true
                let replies = session.replies
                session.replies.removeAll()
                replies.forEach { $0(Response(code: .inProgress, userActivity: nil)) }
            }
        }
    }

    private func session(for intent: RefreshAllIntent) -> Session
    {
        let session = Session()
        sessions[intent] = session
        Task {
            do {
                try await DatabaseManager.shared.start()
                let context = DatabaseManager.shared.persistentContainer.newBackgroundContext()
                let appIDs = await context.perform { InstalledApp.fetchAppsForRefreshingAll(in: context).map(\.objectID) }
                self.queue.async {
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

    private func finish(_ intent: RefreshAllIntent, session: Session, response: Response) {
        guard sessions[intent] === session else { return }
        sessions[intent] = nil
        session.operation = nil
        let replies = session.replies
        session.replies.removeAll()
        replies.forEach { $0(response) }
    }
}
#endif
