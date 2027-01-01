package com.familyshield.agent.comms

/**
 * OSRA Kids Full: the parent's switch for the list of phone calls and texts. A missing answer is "off", see
 * `RuleRepository.socialMonitoringEnabled`. Off means nothing is read for the list, and what is read after it goes on
 * begins at that moment: calls and texts from before are never added later.
 *
 * Texts have a second reader, the check for signs of danger with its own switch. It keeps its place while the list is off.
 */
object CallTextListPolicy {
    const val KEY = "call_text_list"

    /** What one round of reading texts does. */
    enum class TextRound {
        /** Neither reader is on: nothing is read. */
        NOTHING,

        /** One of them was just switched on: remember where the texts are now, read nothing yet. */
        BEGIN_HERE,

        /** Read for the check only. If the list was just switched on, it begins after this round. */
        CHECK_ONLY,

        /** Read for the list, and for the check if that is on. */
        LIST,
    }

    /**
     * [reading] is false once a round found both readers off. [listOpen] is true once the list has its beginning. A phone
     * that was updated has neither stored: its texts were being read, and its list is not open.
     */
    fun textRound(listOn: Boolean, checkOn: Boolean, reading: Boolean?, listOpen: Boolean?): TextRound = when {
        !listOn && !checkOn -> TextRound.NOTHING
        reading == false -> TextRound.BEGIN_HERE
        listOn && listOpen == true -> TextRound.LIST
        else -> TextRound.CHECK_ONLY
    }
}
