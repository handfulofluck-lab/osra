package com.familyshield.agent.security

import android.text.InputFilter
import android.text.method.NumberKeyListener
import android.widget.EditText

/**
 * The three digit forms the Bureaus accept (#771): Western `0–9`, Arabic-Indic
 * `٠–٩` (U+0660–U+0669) and Extended Arabic-Indic `۰–۹` (U+06F0–U+06F9). An Arabic or Urdu keyboard
 * types the latter two, while the product shows Western digits everywhere. Every PIN, pairing code
 * and number is normalised here before any check, hash, comparison or request, so the same digits
 * are one value whichever keyboard typed them.
 */
object Digits {

    fun normalize(value: String): String = buildString(value.length) {
        for (ch in value) append(normalizeChar(ch))
    }

    /** True when every character is a Western digit after [normalize]. `isDigit` also accepts `½`, `②`, … */
    fun isAsciiDigits(value: String): Boolean = value.isNotEmpty() && normalize(value).all { it in '0'..'9' }

    /** What a number field keeps of [typed]: its digits, in the form they were typed. */
    fun only(typed: CharSequence, maxLength: Int = Int.MAX_VALUE): String = typed.filter { it in ACCEPTED }.take(maxLength).toString()

    /**
     * Makes [field] a number field that takes all three forms. Android's own filter for a number [inputType] lets only
     * `0–9` through, so on an Arabic or Urdu keyboard the keys would do nothing. Keyboard and dots stay as [inputType] has them.
     * Other characters go before the length is counted, so a pasted "PIN: 1234" keeps its four digits.
     */
    fun acceptIn(field: EditText, inputType: Int, maxLength: Int) {
        field.inputType = inputType
        field.keyListener = object : NumberKeyListener() {
            override fun getInputType(): Int = inputType
            override fun getAcceptedChars(): CharArray = ACCEPTED
        }
        val digitsOnly = InputFilter { source, start, end, _, _, _ ->
            val part = source.subSequence(start, end)
            only(part).takeIf { it.length < part.length }
        }
        field.filters = arrayOf(digitsOnly, InputFilter.LengthFilter(maxLength))
    }

    private val ACCEPTED: CharArray = (('0'..'9') + ('\u0660'..'\u0669') + ('\u06F0'..'\u06F9')).toCharArray()

    private fun normalizeChar(ch: Char): Char = when (ch) {
        in '\u0660'..'\u0669' -> '0' + (ch - '\u0660')
        in '\u06F0'..'\u06F9' -> '0' + (ch - '\u06F0')
        else -> ch
    }
}
