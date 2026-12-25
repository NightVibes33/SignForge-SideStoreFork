# V6 core reliability follow-up

Based on integrated V5 `33dab659eeba23b3900c6433673497b637df3d44`.

* A single-operation completion referenced its owning RefreshGroup strongly. The group retained this closure (and retained results/contexts), even after the job ended. A weak capture keeps the empty-result error fallback without extending group lifetime.
* UIKit expiration and normal completion both ended the same background-task identifier. A one-shot ownership gate now hands it to exactly one caller, including the early-expiry edge.
* Cancellation during a remote IPA transfer could precede task registration, miss the request, or be ignored if only the enclosing Swift Task was cancelled. The previous mutable task slot and operation-cancelled flag were read across queues without matching locks. A sticky, identity-checked transfer slot handles both cancellation channels, including a dependency still transferring. Progress is clamped; cancelled temporary results are removed before publication.

The core suite extracts the production lease, group completion closure, transfer functions, download delegate, and cancellation gate. It validates ARC release, expiration races, prior and in-flight cancellation, and 200/404 response handling via loopback HTTP with disposable files. The UI, actual iOS background expiration, mobile network transitions, and device install remain device checks. Signing/entitlements and pairing are unchanged.

A fourth defect involved concurrent work on one bundle: progress was checked before an await and registered much later, permitting two pipelines, and cancellation/UI lookup could drop ownership before cleanup. A claim now covers both operation categories atomically before suspension. The owner releases by progress-token identity, even on thrown errors; stale cleanup cannot evict a new operation started by a completion handler. Multiple requested bundle IDs that conflict now receive explicit cancellation results instead of silently disappearing. The regression runs 96 simultaneous update/refresh claims, verifies independent bundles, and exercises cancellation, retry and stale cleanup against the production methods.
