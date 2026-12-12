/**
 * Push delivery contracts (Phase 2a). Providers are deliberately transport-only: they take a
 * ready payload and a token and report one of three outcomes. Everything about *who* gets *what*
 * (token lookup, severity policy, pruning) lives in `notify.ts`, so it can be unit-tested with a
 * fake provider and so FCM/APNs can be swapped without touching alert code.
 */

export type PushPlatform = "android" | "ios" | "web";

export interface PushMessage {
  /** Omitted only for a data-only message (the device wake): there is nothing to show, only to act on. */
  title?: string;
  body?: string;
  /** Flat string map; FCM data payloads and APNs custom keys are both string-valued. */
  data: Record<string, string>;
  /** Stable notification group for the iOS lock screen. */
  threadId?: string;
  /** Optional APNs coalescing ID, separate from the visible notification group. */
  apnsCollapseId?: string;
  /** "high" wakes the device; "normal" is batched by the OS. Critical alerts are always high. */
  priority: "high" | "normal";
  /**
   * True → the payload carries no `notification` block, so no operating system displays anything and
   * the app's own service handles it. This is what a *wake* is (#319): the child device must not be
   * able to learn a command from a push, and the parent's lock screen must not show one.
   */
  dataOnly?: boolean;
  /**
   * iOS parent alerts (#410): the visible text is built from these localization keys, never from a literal
   * string, so the child's name and the alert text never travel to Apple. The keys live in the parent app's
   * `Runner/*.lproj/Localizable.strings` catalogs.
   */
  locKeys?: { titleKey: string; bodyKey: string };
  /** FCM `collapse_key` for Android; one wake reads every unseen alert, so repeated wakes are redundant. */
  collapseKey?: string;
  /**
   * iOS APNs interruption policy: #1305 SOS and #750 ring can be time-sensitive to break through
   * Focus, with critical SOS gated on its entitlement. #1512 quiet alerts are passive and silent.
   */
  interruptionLevel?: "passive" | "active" | "time-sensitive" | "critical";
  /** Bundled iOS notification sound; #760 uses the child app's ring.wav. */
  sound?: string;
  /**
   * Deliver a visible notification under the child's APNs topic. Data-only wakes use the same
   * topic and neither is sent when the child topic is unconfigured.
   */
  deviceTarget?: boolean;
}

export type PushResult =
  /**
   * `messageId` is the transport's own handle for the message when it reports one — FCM's
   * `projects/<p>/messages/<id>` (#673). The wake log prints it because that id is the only thing an
   * operator can take to the provider's log to see whether, and when, the push was delivered; a
   * provider that reports nothing (APNs here) omits it, and so does a body that does not parse.
   */
  | { ok: true; messageId?: string }
  /** The token is dead (unregistered / 410): the caller must delete it. */
  | { ok: false; invalidToken: true; reason: string }
  /** Transient or configuration failure; token stays. */
  | { ok: false; invalidToken: false; reason: string };

export interface PushProvider {
  readonly platform: PushPlatform;
  /** APNs only: whether it can send the child device wake (`APNS_DEVICE_BUNDLE_ID` is set, 5.5 PR D). */
  readonly canWakeDevices?: boolean;
  send(token: string, message: PushMessage): Promise<PushResult>;
}

/** Minimal fetch shape so providers can be tested without the network. */
export type FetchLike = (input: string, init?: RequestInit) => Promise<Response>;
