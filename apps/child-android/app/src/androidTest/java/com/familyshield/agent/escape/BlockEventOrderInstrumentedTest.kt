package com.familyshield.agent.escape

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.Description
import org.junit.runner.RunWith
import org.junit.runners.model.Statement

/** Controls for [BlockEventOrder] (#741, #1879): the failure text must be right before anyone relies on it. */
@RunWith(AndroidJUnit4::class)
class BlockEventOrderInstrumentedTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()

    /** Mutants: dropping the finish reason, losing the task-to-screen link, or keeping clean-up events. */
    @Test
    fun namesTheScreenTheReasonAndTheOrder() {
        val block = "com.osratech.child/com.familyshield.agent.enforcement.BlockActivity"
        val lines = sequenceOf(
            "--------- beginning of events",
            "  100.100  500  520 I ActivityTaskManager: START u0 {flg=0x10000000 cmp=$block (has extras)} " +
                "with LAUNCH_SINGLE_TASK from uid 10190 result code=0",
            "  100.110  500  520 I wm_create_activity: [0,77,12,$block,NULL,NULL,NULL,268435456]",
            "  100.200  900  900 I wm_on_resume_called: [77,com.familyshield.agent.enforcement.BlockActivity,RESUME_ACTIVITY,3]",
            "  100.250  500  520 I ActivityTaskManager: START u0 {act=android.intent.action.MAIN " +
                "cat=[android.intent.category.HOME] flg=0x10200000} with LAUNCH_SINGLE_TASK from uid 1000 result code=0",
            "  100.300  500  520 I wm_finish_activity: [0,88,13,com.example.private/.Secret,app-request]",
            "  100.400  500  520 I wm_task_removed: [12,12,0,recent-task-trimmed]",
            "  100.900  500  520 I wm_finish_activity: [0,77,12,$block,app-request]",
        )
        val order = BlockEventOrder.summarize(lines, emptySet(), startMs = 100_000, endMs = 100_800)
        assertEquals(
            "+100 start block uid=10190 | +110 create_activity block#1 | +200 on_resume_called block#1 | " +
                "+250 start home uid=1000 | +400 task_removed block#1 recent-task-trimmed",
            order,
        )
        assertFalse("Screens outside the test must never be named", order.contains("private"))
    }

    /** Mutants: missing our own Home decision, or passing on free text under the same tag. */
    @Test
    fun showsTheServicesOwnDecisionsAndNothingElse() {
        val lines = sequenceOf(
            "  100.100  900  900 I OsraBlockTrace: home seq=1 source=window pending=false",
            "  100.110  900  900 I OsraBlockTrace: home seq=1 accepted=true",
            "  100.200  900  900 I OsraBlockTrace: raise",
            "  100.300  900  900 I OsraBlockTrace: raise com.example.private",
            "  100.400  900  900 I OsraBlockTrace: check start=1200 reads=9",
            "  100.400  900  900 I OsraBlockTrace: check after=1200",
            "  100.410  900  900 I OsraBlockTrace: hold start",
            "  100.660  900  900 I OsraBlockTrace: hold end=launcher reads=1 after=250",
            "  100.670  900  900 I OsraBlockTrace: hold end=com.example.game reads=1 after=250",
        )
        assertEquals(
            "+100 service home seq=1 source=window pending=false | +110 service home seq=1 accepted=true | +200 service raise | +400 service check start=1200 reads=9 | +400 service check after=1200 | +410 service hold start | +660 service hold end=launcher reads=1 after=250",
            BlockEventOrder.summarize(lines, emptySet(), startMs = 100_000, endMs = 101_000),
        )
    }

    /** Mutant: printing a reason Android did not define, which can carry another app's component name. */
    @Test
    fun unknownReasonsBecomeAFixedWord() {
        val block = "com.osratech.child/com.familyshield.agent.enforcement.BlockActivity"
        fun order(tag: String, text: String) = BlockEventOrder.summarize(
            sequenceOf("  100.100  500  520 I wm_create_activity: [0,77,12,$block,NULL,NULL,NULL,0]", "  100.200  500  520 I $tag: $text"),
            emptySet(), startMs = 100_000, endMs = 101_000,
        ).substringAfter(" | ")
        val odd = "synthetic.unlisted/.DemoActivity"
        assertEquals("+200 finish_activity block#1 other", order("wm_finish_activity", "[0,77,12,$block,$odd]"))
        assertEquals("+200 destroy_activity block#1 other", order("wm_destroy_activity", "[0,77,12,$block,$odd]"))
        assertEquals("+200 task_removed block#1 other", order("wm_task_removed", "[12,12,0,removeLastChild $odd]"))
        assertEquals("+200 on_stop_called block#1", order("wm_on_stop_called", "[77,$block,$odd,1]"))
        assertEquals("+200 finish_activity block#1 app-request", order("wm_finish_activity", "[0,77,12,$block,app-request]"))
        assertEquals("+200 destroy_activity block#1 finish-imm:idle", order("wm_destroy_activity", "[0,77,12,$block,finish-imm:idle]"))
        assertEquals("+200 task_removed block#1 remove-task", order("wm_task_removed", "[12,12,0,remove-task]"))
    }

    /** Mutants: swallowing the failure, dropping its cause, or running the test body twice. */
    @Test
    fun keepsTheOriginalFailureAndRunsTheTestOnce() {
        val original = AssertionError("cover absent")
        var runs = 0
        val rule = BlockEventOrder(instrumentation) { emptySet() }
        val failure = runCatching {
            rule.apply(
                object : Statement() {
                    override fun evaluate() {
                        runs++
                        throw original
                    }
                },
                Description.EMPTY,
            ).evaluate()
        }.exceptionOrNull()
        assertEquals(1, runs)
        assertTrue(failure is AssertionError)
        assertSame(original, failure?.cause)
        assertTrue(failure?.message.orEmpty().startsWith("cover absent blockOrder=["))
    }

    /** The real log must be readable here, or a real failure would only say "no matching events". */
    @Test
    fun readsARealHomePressFromTheDeviceLog() {
        val device = EscapeTestSupport.configureUiDevice(instrumentation)
        val rule = BlockEventOrder(instrumentation) { emptySet() }
        var order = ""
        rule.apply(
            object : Statement() {
                override fun evaluate() {
                    device.pressHome()
                    device.waitForIdle()
                    order = rule.read()
                }
            },
            Description.EMPTY,
        ).evaluate()
        assertTrue("Home press must appear in the event order, got [$order]", order.contains("start home"))
    }
}
