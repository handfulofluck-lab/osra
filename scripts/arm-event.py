# The arm with the launcher's own event time. Run inside apps/child-android by repeat-rows.sh.
p='app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt'
s=open(p,encoding='utf-8',newline='').read().replace('\r\n','\n')
def r(a,b):
    global s; assert s.count(a)==1,(a[:80],s.count(a)); s=s.replace(a,b)
r('if (!homeSentNow) advanceDeferredRaise(foreground, snapshot)','if (!homeSentNow) advanceDeferredRaise(foreground, snapshot, event)')
r('private fun advanceDeferredRaise(frontPackage: String?, snapshot: WindowSnapshot) {','private fun advanceDeferredRaise(frontPackage: String?, snapshot: WindowSnapshot, event: AccessibilityEvent) {')
r('''        if (fullScreenWindowOf(snapshot, pendingPkg)) return
        val launcherFront = frontPackage != null && packageFacts.homePackages().contains(frontPackage)
''','''        val visible = fullScreenWindowOf(snapshot, pendingPkg)
        val landed = event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED &&
            event.packageName?.toString() in packageFacts.homePackages() && event.eventTime > homeSentUptimeMs
        if (event.packageName?.toString() in packageFacts.homePackages()) {
            Log.i(BLOCK_TRACE_TAG, "launcher event landed=$landed visible=$visible age=${event.eventTime - homeSentUptimeMs}")
        }
        if (visible && !landed) return
        val launcherFront = landed || frontPackage != null && packageFacts.homePackages().contains(frontPackage)
''')
r('            val accepted = performGlobalAction(GLOBAL_ACTION_HOME)\n            Log.i(BLOCK_TRACE_TAG, "home seq','            homeSentUptimeMs = SystemClock.uptimeMillis()\n            val accepted = performGlobalAction(GLOBAL_ACTION_HOME)\n            Log.i(BLOCK_TRACE_TAG, "home seq')
r('    private val raiseCheck = Runnable { raiseAgainIfLost() }\n','    private val raiseCheck = Runnable { raiseAgainIfLost() }\n    private var homeSentUptimeMs = Long.MAX_VALUE\n')
open(p,'w',encoding='utf-8',newline='').write(s)
