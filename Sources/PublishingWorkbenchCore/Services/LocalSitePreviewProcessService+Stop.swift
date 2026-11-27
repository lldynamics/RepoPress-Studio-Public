import Foundation
import PublishingCoreSupport

extension LocalSitePreviewProcessService {
  public func stop() {
    let (session, proc) = state.withLock { current in
      let snapshot = (current.quartzSession, current.process)
      clearState(&current)
      return snapshot
    }
    session?.stop()
    proc?.terminate(gracePeriod: 1)
  }

  /// Detach only the session owned at request time. A queued termination must
  /// never reach back into mutable state and stop a subsequently launched server.
  func makeStopTask() -> Task<Void, Never> {
    let (session, process) = state.withLock { current in
      let snapshot = (current.quartzSession, current.process)
      clearState(&current)
      return snapshot
    }
    let executor = stopExecutor
    return Task {
      await executor.stop(session: session, process: process)
    }
  }

  public func stopAsync() async {
    await makeStopTask().value
  }
}

/// Runs the blocking process termination path away from the caller's actor.
/// The service remains lock-protected because synchronous start/status/stop
/// calls and the application termination hook still share the same instance.
actor LocalSitePreviewStopExecutor {
  func stop(session: QuartzStaticPreviewSession?, process: ManagedPOSIXProcessGroup?) {
    session?.stop()
    process?.terminate(gracePeriod: 1)
  }
}
