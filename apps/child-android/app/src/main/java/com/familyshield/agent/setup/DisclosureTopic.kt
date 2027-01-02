package com.familyshield.agent.setup

import androidx.annotation.ArrayRes
import androidx.annotation.StringRes
import com.familyshield.agent.R

/**
 * ADR-0021 decision 6 (#442): what each prominent-disclosure screen says. One screen ([DisclosureActivity]) shows
 * every topic, so a new sensitive access needs an entry here, its strings, and a line in [forGrant]; the layout,
 * the two buttons and the result handling are shared.
 *
 * The words are statements about what the app does, checked by a reviewer against the code. If the app starts
 * sending something new, the text changes first.
 */
enum class DisclosureTopic(
    @StringRes val titleRes: Int,
    @StringRes val introRes: Int,
    /** Bullets under the intro, in order. */
    val pointRes: List<Int> = emptyList(),
    /** Closing paragraph: what is hidden, who sees it, what it is never used for. */
    @StringRes val closingRes: Int? = null,
    /** Names shown as one line right under the intro, for a disclosure about particular apps. */
    @ArrayRes val namesRes: Int? = null,
    /** More paragraphs, in order, for a text that is not a list of points. */
    val paragraphRes: List<Int> = emptyList(),
) {
    ACCESSIBILITY(
        titleRes = R.string.disclosure_accessibility_title,
        introRes = R.string.disclosure_accessibility_intro,
        pointRes = listOf(
            R.string.disclosure_accessibility_point_apps,
            R.string.disclosure_accessibility_point_settings,
            R.string.disclosure_accessibility_point_web,
            R.string.disclosure_accessibility_point_text,
            R.string.disclosure_accessibility_point_search,
        ) + EditionDisclosurePoints.accessibility,
        closingRes = R.string.disclosure_accessibility_closing,
    ),
    /** Before usage access, for the list of installed apps and the screen time. Its answer is kept in [AppInfoSharing]. */
    APP_INFO(
        titleRes = R.string.disclosure_app_info_title,
        introRes = R.string.disclosure_app_info_intro,
        pointRes = listOf(
            R.string.disclosure_app_info_point_list,
            R.string.disclosure_app_info_point_use,
            R.string.disclosure_app_info_point_new,
        ),
        closingRes = R.string.disclosure_app_info_closing,
    ),
    LOCATION(
        titleRes = R.string.disclosure_location_title,
        introRes = R.string.disclosure_location_intro,
    ),
    WEB_FILTER(
        titleRes = R.string.disclosure_web_filter_title,
        introRes = R.string.disclosure_web_filter_intro,
    ),

    /**
     * ADR-0076 (#1981), Google Play edition only. Nothing opens it yet: the listener part adds the route. Unlike the
     * others, the tap is remembered, under the server's disclosure id ([PreviewDisclosure]).
     */
    MESSAGE_PREVIEWS(
        titleRes = R.string.disclosure_preview_title,
        introRes = R.string.disclosure_preview_what,
        namesRes = R.array.preview_app_names,
        paragraphRes = listOf(
            R.string.disclosure_preview_why,
            R.string.disclosure_preview_exclusions,
            R.string.disclosure_preview_control,
        ),
    ),
    ;

    companion object {
        /**
         * The disclosure a grant needs before its Android screen may open, or null when it needs none. The `when`
         * has no `else` on purpose: a new grant does not compile until someone decides.
         */
        fun forGrant(grant: OnboardingPolicy.Grant): DisclosureTopic? = when (grant) {
            OnboardingPolicy.Grant.ACCESSIBILITY -> ACCESSIBILITY
            OnboardingPolicy.Grant.USAGE_ACCESS -> APP_INFO
            OnboardingPolicy.Grant.LOCATION -> LOCATION
            OnboardingPolicy.Grant.WEB_FILTER -> WEB_FILTER
            // OSRA Kids Full only today; the Play message alerts (#1981) add their own topic here.
            OnboardingPolicy.Grant.NOTIFICATION_LISTENER,
            OnboardingPolicy.Grant.OVERLAY,
            OnboardingPolicy.Grant.DEVICE_ADMIN,
            OnboardingPolicy.Grant.NOTIFICATIONS,
            OnboardingPolicy.Grant.PRIVATE_DNS,
            OnboardingPolicy.Grant.BATTERY,
            OnboardingPolicy.Grant.USB_DEBUGGING,
            OnboardingPolicy.Grant.INSTALL_UPDATES,
            -> null
        }

        fun fromName(name: String?): DisclosureTopic? = values().firstOrNull { it.name == name }

        /** Only an OK result that names its topic is an agreement. Back, Not now and a lost result are all "no". */
        fun agreed(resultOk: Boolean, topicName: String?): DisclosureTopic? =
            if (resultOk) fromName(topicName) else null

        /**
         * "Not now" goes to the setup list, where the feature shows as off, instead of back to the step that asks
         * for it again. Screens outside the guided steps (parent settings, the final page) stay as they are.
         */
        fun stageAfterNotNow(stage: GuidedStage?): GuidedStage? =
            if (stage == GuidedStage.PERMISSION_STEP) GuidedStage.CHECKLIST else stage
    }
}
