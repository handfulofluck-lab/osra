# ADR-0072: Windows service recovery after unconfirmed runtime cleanup

Status: proposed. This records the recovery design accepted in the private security review of the Windows
enrollment boundary follow-up. The design was written by Neon, reviewed for architecture by Claude, and
reviewed for security by Ahmed. Codex accepted it as the design basis on 15 Dec 2026. It authorises no code,
installer change, service configuration, demonstration on a real machine or release. Implementation waits
for Codex's go, and the implementation and installer deltas need Ahmed's review.

## Context

#1917 (merged as `94dbde253e`) bounded how `RuntimeCoordinator` waits for a paired runtime
host to stop. It added a 2 / 4 / 8 / 16 / 30 s retry backoff and a 10 s wait for stop and late cleanup. A
host is disposed once, by the cleanup owner. No replacement host starts while cleanup is in flight or
marked unconfirmed (`_cleanupUnconfirmed`).

That bound limits how long the coordinator waits. It does not bring the runtime back. When cleanup cannot be
confirmed, the coordinator refuses to start a replacement, which is correct because a second host could run
beside a surviving one. But nothing then ends the state: the service process stays up, the runtime stays
stopped, and only a manual service restart or a reboot recovers the computer. The service has no failure
actions configured, and the process does not exit on this path.

Forces:

- One active runtime per computer, never two. The existing pairing and data separation guarantees must hold
  across any restart.
- A restart loop must be impossible, even with a broken host that fails the same way every time.
- An intentional stop (`sc stop`, shutdown) must stay stopped.
- Evidence on the computer (`status.json`, the Application Event Log) can be stale and can be written by
  other local processes. It cannot be the proof that protection came back.
- A parent must be able to see that protection on a computer is paused, not just that it is quiet.
- The fault is rare and not triggerable by the child. Accepting fewer restarts is therefore acceptable, but
  only if it is written down.
- Windows Service Control Manager (SCM) failure actions count failures until a failure-free reset period
  passes. They are not a rolling window.

## Decision

### 1. Controlled fault exit

When `_cleanupUnconfirmed` latches in a live process that is not shutting down, the service consults a
persisted fault budget (section 2). If the budget allows it, the service:

1. records the fault time in the budget **before** exiting;
2. sends one bounded, authenticated degraded check-in (section 4);
3. writes `degraded_cleanup_unconfirmed` to `status.json` and Event ID 5101 (best-effort diagnostics);
4. exits with the controlled non-zero code **42**, so SCM restarts it as a fresh process.

The exact handoff of the exit code from `Microsoft.Extensions.Hosting.WindowsServices` 8.0.0 to SCM
(`Environment.ExitCode` with `StopApplication()`, `Environment.Exit`, or `ServiceBase.ExitCode`) is
unverified. It is decided on a disposable Windows instance before implementation closes.

An intentional stop or OS shutdown writes `stopped_clean`, exits **0** even if a late `Dispose()` throws, and
never triggers a restart.

### 2. Fault budget, kept apart from current health

- **Rolling budget:** at most **3** controlled fault exits in **60 minutes**. The parameters are injectable
  for tests.
- **Storage:** `%PROGRAMDATA%\OSRA\recovery-history.json`, using the same protected directory and file rules
  as the restriction store. SYSTEM and Administrators have write access only, inheritance is off, reparse
  points are rejected, and the file is replaced atomically. A standard user cannot write, lock or corrupt it,
  and a test proves a non-admin write is refused.
- **Content:** fault timestamps only (UTC). It holds no exception text, paths, machine names or family data.
- **Retention:** keep the most recent 3 timestamps and trim only when a newer fault displaces one. Never
  delete on read. At fault time, count the stored timestamps with `now − t < 60 min`. A timestamp in the
  future counts.
- **Decision:** with fewer than 3 counted, exit 42. With 3 or more, or if the store cannot be read or the new
  entry cannot be persisted, **do not exit**. Log Event ID 5102, hold `degraded_cleanup_unconfirmed`, keep
  sampling paused and start no replacement host.
- **Clock:** wall-clock UTC. Because entries are kept rather than pruned, a backward clock jump can only
  block an exit that would otherwise be allowed. It can never allow an extra one.
- **Eligibility is not a trigger:** a fault aging out of the window never restarts a halted process. It only
  lets a later fault in a live process exit.
- **The budget never blocks a normal start:** a fresh service start or a reboot always runs the coordinator
  and enforces, whatever the stored history holds. The budget is consulted only when a new
  `_cleanupUnconfirmed` occurs.
- **Current health is per process and separate from the budget.** A clean start writes `starting`, then
  `running` once the paired runtime has started (Event ID 5103). It never clears the fault history.

### 3. Out-of-process residue is reconciled before a host starts

A fresh process is safe only for resources that die with the old one. At startup, before
`RuntimeCoordinator` starts any host:

| Resource | Survives exit? | Startup rule |
|---|---|---|
| Tray processes in interactive sessions | yes | `TraySupervisor` adopts existing tray processes and never starts duplicates. The tray holds no enforcement host. |
| WinINET system proxy of the first filter (removed, ADR-0083) | yes | Clear it in every signed-in account if it is exactly OSRA's old address, preserving unrelated values. |
| Local proxy listener, named pipes | no | Opened fresh by the new process. |
| SQLite database and WAL, `status.json` | files yes, locks no | The store opens and checkpoints normally. `status.json` is overwritten with `starting` and the new process identity. |
| Local root certificate of the first filter (removed, ADR-0083) | yes | Remove it. |
| DNS lists of the connections and browser policies (#624, ADR-0083) | yes | Paired: the filter recognises its own values and takes them over. Not paired: put the saved values back. |
| WFP rules on ports 53 and 853 (#624, ADR-0083) | no | They are in a dynamic session; Windows deletes them with the process. |
| Scheduled tasks | none today | Any future change that adds one must extend this table and its startup rule. |

Clearing a stale proxy opens a short unfiltered gap until the host re-applies it. That is the same as a
normal boot and is accepted.

### 4. The server decides whether protection came back

- The existing HMAC-authenticated device telemetry route carries two additive, content-free fields. There is
  no new endpoint.
  - `runtimeHealth`: a closed enum, `running` or `degraded_cleanup_unconfirmed`.
  - `serviceStartedAtUtc`: when the current service process started. It changes on every restart.
- The server validates both fields on their own, like `capabilities` and `osVersion` in `routes/devices.ts`.
  An invalid value is dropped and not stored. It never counts as a health signal, and it never rejects the
  telemetry beside it. The fields never carry exception text, paths or machine names.
- On entering the degraded or halted state, the outer service host (which already holds the device
  credentials) sends **one** bounded degraded check-in, because the telemetry uploader runs inside the
  stopped runtime.
- **Confirmed recovery** means an authenticated check-in with `runtimeHealth = running` and a
  `serviceStartedAtUtc` strictly newer than the degraded check-in's.
- In two cases recovery is **unknown**, never confirmed:
  - the restarted process's start time is not newer, for example after a clock correction;
  - no degraded check-in reached the server before the exit.
- `status.json` and Event IDs 5101 to 5104 are secondary diagnostics for support on the computer.
  - `status.json` is fresh only when `0 ≤ now − updatedAt ≤ 120 s` (twice the 60 s cadence) and its process
    identity matches the live service.
  - An `updatedAt` in the future is `uncertain`.
  - A failed `status.json` write logs Event ID 5104.

### 5. Parent visibility and the offline backstop

- A `degraded_cleanup_unconfirmed` check-in can drive a parent-visible "protection paused on this computer,
  restart needed" state. The screen and wording belong to a separate Parent change and go to the UI/UX and
  language Bureaus.
- The server never depends on that last check-in. The existing device-silence job (`deviceSilence.ts`) is the
  backstop.
  - A previously online Windows device qualifies on the first five-minute tick **strictly after** 30 minutes
    of silence (`DEVICE_SILENT_MINUTES`), typically 30 to 35 minutes when the scheduler is healthy.
  - A device that is already offline does not alert again.
  - That signal is generic silence. It cannot tell why the service stopped, and it does not guarantee when a
    push reaches the parent.
  - The platform comes from the device record, never from the job's metadata window name (`android`), which
    also covers Windows.

### 6. SCM failure actions as the outer bound

The installer configures failure actions with three restarts (15 s, 60 s, 300 s), a terminal **none**
action, `reset` of 86,400 s, and the failure-actions flag set so a non-zero exit counts as a failure.

`reset` is a failure-free period, not a rolling window. Faults under 24 h apart keep advancing the count, and
once the list is used up the terminal action applies. The exact `sc.exe` syntax for the terminal action is
verified with `sc qfailure` on the disposable instance.

The two bounds interact. With faults at 0, 5, 10 and 70 minutes, the in-app budget allows the fourth exit
but SCM has no restart left. The service ends STOPPED with exit code 42 and no process to log 5102. Support
reads STOPPED with exit 42 as **not recovered**, and the server already has the degraded check-in or the
silence alert.

## Alternatives considered

1. **Keep waiting in-process (status quo).** It is safe against overlap but never recovers without a person.
   Rejected.
2. **Kill the host's threads and start a replacement in the same process.** .NET cannot safely abort a host
   that will not stop, so a replacement could run beside a surviving one. Rejected.
3. **Restart without a budget, relying only on SCM.** SCM's count resets only after a failure-free period,
   so a host that fails every few minutes would cycle until the action list runs out. The budget must live
   with the service, in a store a standard user cannot change. Rejected as the only bound; kept as the outer
   bound.
4. **Prove recovery from local evidence (`status.json`, Event Log).** That evidence can be stale or written
   by other local processes. It is kept as support diagnostics only.
5. **A new health endpoint.** It is unnecessary: the existing authenticated telemetry route carries two
   validated fields. Rejected to avoid a new surface.

## Consequences

- A rare unconfirmed cleanup now usually recovers on its own, in seconds to minutes, without a reboot.
- **"Fail safe" here means fewer restarts.** At the cap, or when the history store cannot be read, the
  computer stays unprotected until a manual restart or reboot. That trade protects against restart loops at
  the cost of longer unprotected time. It is accepted because the fault is rare and not child-triggerable,
  and because the parent is told (section 5).
- Two bounds (in-app and SCM) must be explained to support. The 0 / 5 / 10 / 70 minute case ends STOPPED by
  design.
- The telemetry contract gains two fields, so server validation and tests must land with the client change.
- Any future feature that creates out-of-process state must add a row to section 3.

## Verification required before closure

- **Unit tests** with an injected clock and exit seam and no sleeps, covering cases T-A1 to T-G4 from the
  review. These include:
  - the in-time throwing `Dispose()` rows (T-A1 and T-A2);
  - the 0 / 5 / 10 / 15 minute flapping sequence;
  - the 59:59.999 and 60:00.000 window boundary;
  - both backward-clock controls;
  - an unreadable and an unwritable history store;
  - an intentional stop with a throwing `Dispose()`;
  - an unwritable `status.json`;
  - the two `unknown` recovery cases;
  - a normal start with 3/3 stored history still enforcing;
  - a non-admin write to the history store being refused;
  - an invalid `runtimeHealth` or `serviceStartedAtUtc` dropped without storing, while the rest of the upload
    is kept;
  - eligibility is not a trigger: time passing alone never restarts a halted process (T-B5);
  - the device-silence boundary for a Windows device, the first tick strictly after 30 minutes with no
    repeat alert (T-G4). There are no Windows cases in `device-silence.test.ts` today.
- The review names **22 cases**. Every one is **planned until run**. Variants of a case, such as two stop
  outcomes, are counted separately and are not added to the 22. Three fixture rules, checked against
  `RuntimeCoordinator.cs` and `RuntimeCoordinatorRecoveryTests.cs` at `94dbde253e`:
  - **T-A1 and T-A2 take different paths:** the completed-stop path (lines 505–513) and the asynchronous
    path (lines 526–536). T-A2 waits until the injected timeout delay is registered before completing the
    stop task. That proves the asynchronous path ran without relying on wall time.
  - **T-A3 extends the existing failed-start check** (test lines 352–387) through the next attempt and
    asserts zero replacement factory calls. A successful stop and an asynchronous stop fault are separate
    variants.
  - **T-A4 must reach the uncertain-host branch** (lines 315–342). The first failed start uses a failed
    stop and a successful disposal. Disposal then fails on the second call only. The test asserts that
    call count, and no replacement on the following attempt, for both retry stop outcomes (lines
    428–485). An always-throwing fixture could pass without ever reaching the retry.
- **A disposable Windows instance with no family data:**
  - an intentional stop stays stopped;
  - exit 42 restarts to a new process ID;
  - the cap stops restarts;
  - `sc qfailure` and `sc queryex` are read after each step, through both exit-code routes;
  - one row where a stale proxy survives exit 42, recording which profile owns the setting, checking it
    before and after, preserving unrelated values, and showing the proxy re-applied after a paired start;
  - a clean teardown (`sc stop`, `sc delete`).
- The recovery policy, independent synthetic results, the bounded retry evidence and the final health state
  are recorded on the tracking issue before the Windows build ships.
