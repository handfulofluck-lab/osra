# ADR-0083 — The Windows web filter is a DNS resolver for the whole computer

- **Status:** proposed.
- **Date:** 2026-12-24
- **Deciders:** the design was settled on #624 (25 Nov 2026) and in ADR-0041 D6; Ahmed holds the R3 key. Claude drafted
  this record while building it.
- **Related:** #624, ADR-0015 (Android's DNS filter), ADR-0041 D6, ADR-0072 §3 (what a dead service leaves behind).
- **Scope:** the Windows computer app. No family gets it before the checks below have passed. What the filter cannot
  stop is recorded in the private security repository, not here.

## Context

The first filter was a proxy that wrote its address into the settings of the account it ran in. Since the app became a
Windows service, that is the service's own account, so a child's browser never used it. HTTPS sites were only filtered
with an extra root certificate, which ADR-0041 rejects.

A filter for the whole computer sits in the path of everything the family does online. The first rule is therefore:
**a crash or a removal must never leave the computer without internet**, not even for the time until a restart.

## Decision

1. **A resolver inside `OSRA Service`** answers on `127.0.0.1` and `::1`, port 53, and nowhere else. It uses the same
   rules in the same order as Android: OSRA's own server is always open; a pause closes everything else, helplines and
   allowed sites included (#617); then helplines are open; then allowed, blocked and category sites; then SafeSearch and YouTube Restricted Mode.
2. **Every connection's DNS list becomes** `127.0.0.1, up to three of the network's own servers, 1.1.1.1, 8.8.8.8`
   (and the same for IPv6). When the resolver is gone, Windows goes on to the next server by itself.
3. **A Windows Filtering Platform rule closes ports 53 and 853** for every program but `OSRA.Service.exe` in the service's own account. The rule is in
   a dynamic session, so Windows deletes it when the process ends, however it ends.
4. **Together, 2 and 3 are the crash plan.** No code has to run after a crash. A watchdog thread also takes the rule away
   when the resolver stops answering while the process lives on.
5. **Browser policies for the computer** keep encrypted DNS off in Chrome, Edge, Firefox and Windows, and SafeSearch and
   YouTube Restricted Mode on while the parent has them on. A stricter earlier value stays.
6. **Earlier values are saved in `HKLM\SOFTWARE\OSRA\WebFilter` before each change.** Restoring touches only what is still
   OSRA's own value. A list of OSRA's without a saved value goes back to automatic.
7. **Order in:** resolver, a test question, connections, firewall, policies. **Order out:** firewall, connections, policies,
   resolver.
8. **A service stop** gives DNS back and keeps the browser policies. **A paused plan, the end of protection, an unpaired
   computer and removal** put everything back. The uninstaller runs `OSRA.Service.exe --uninstall-cleanup` as SYSTEM.
9. **When the filter cannot run, the computer is open** and the parent gets one warning an hour at most. It tries again
   after a minute.
10. **A blocked site is reported as on Android** (#830, #1218, #1222): each site at most once in ten minutes, with the
    day's count, and the server groups them. The host goes along only while the server's `siteNames` switch is on, never
    a path. While it is off or missing, all sites share one count without a name. No site name is written to a log. The
    count that survives a restart is saved under a keyed hash, and key and counts go with the day.
11. **The proxy, HTTPS inspection, its root certificate and `reset-proxy.bat` are gone.** Their leftovers are cleaned in
    each account that signs in, and only if they are exactly OSRA's. That runs beside the filter, never before it, because an account's own entries can
    be anything and any number: only the name is read out of a certificate, and an account with more than 2,000 is left alone,
    which the service log says.
12. **Very many questions cost speed, never the filter.** Only a question for another server takes one of 256 places, and
    without a free place it is dropped. What is decided on the computer, and the filter's own check, need no place. TCP has
    32 connections of its own, and OSRA's server has 8 places of its own. A name longer than DNS allows (255 bytes) is no
    question and gets no answer.

13. **Port 53 on this computer is kept for the service** by a second, lasting rule: programs of ordinary accounts cannot
    listen on it, also while the service is stopped, has crashed or has not started yet. Services and administrators can.
    It closes no connection, so it cannot take the internet away, and it goes with the browser policies (8). When another
    program has the port all the same, the service's log names it.
14. **A missing answer counts only when the resolver had its turn.** While other programs keep the whole processor busy and
    the service hardly runs, the filter stays. A resolver that hangs, or loops, still opens the computer.

## Alternatives considered

| Alternative | Why rejected |
|---|---|
| Write the proxy setting into every account | A browser can ignore it, and HTTPS still needs a root certificate |
| `127.0.0.1` alone in the DNS list | A crash takes the internet away until the service is back |
| Rules in Windows Defender Firewall | They stay after a crash, and there a block always beats an allow, so OSRA itself would be blocked |
| A kernel driver | More control, but a driver to sign and support, and a fault can stop the whole computer |
| Another 127.x.x.x address when 127.0.0.1 is taken | A program that listens on all addresses closes those too |
| The hosts file | No categories, no pause, no wildcard; other tools write it too |

## Consequences

- **Positive:** the rules hold for every account and every program that uses the computer's DNS.
- **Negative:** the browser shows its own "can't be reached" page, not OSRA's. OSRA's page needed the proxy.
- **Negative:** a filter by name cannot see a path, so a helpline that shares a site with other pages cannot be told apart.
- **Negative:** a page that is already open can stay open until the browser drops its connection.
- **Negative:** if the network's own servers do not answer, a question goes to Cloudflare or Google, as on Android.
- **Negative:** another program that already uses port 53 on this computer keeps the filter off, and the parent is told. An
  alert that does not arrive is sent again a minute later, and the device's page shows the web filter as not available.
- **Negative:** after a crash, a site that was blocked a moment before can stay closed for a few seconds more. Windows remembers
  the answer for the 5 seconds that it allows, and nothing is left running that could clear it. A stop clears it.
- **For support:** while OSRA is on the computer, a program in an ordinary account that wants port 53 for itself, such as a
  developer's own DNS server, is refused (13). It works again when OSRA is removed. An administrator can still run one, but
  then the filter is off.
- **Changed for families:** a pause also closes the sites on the allowed list, as on Android.
- **Negative:** after the third restart, one more crash within a day leaves the service stopped until the computer restarts, and the computer is
  unfiltered. The parent hears of it as "Device stopped reporting", 30 to 35 minutes after the last contact
  (ADR-0072 §5), not from the filter.
- Needs Windows 10 version 2004 (build 19041) or later.

## How it is checked

Unit tests run the whole decision and every setting in memory. `run-windows-web-filter.ps1` installs the real package on
GitHub's Windows machine and checks a child's standard account, three browsers, a repair, an update, a stop, a crash and
a removal (`docs/TESTING.md`). Windows 11 on a family's own network is a hand check before the first family.
