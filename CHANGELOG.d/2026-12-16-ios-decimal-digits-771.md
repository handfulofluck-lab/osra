### iPhone agent — parent PIN and pairing code accept Arabic-Indic and Persian digits (#771)
- Parent PIN entry, PIN verification and pairing-code submission normalise ASCII, Arabic-Indic
  (`٠-٩`) and Extended Arabic-Indic (`۰-۹`) digits to ASCII before validation, hashing, comparison
  and the claim request. Unsupported characters such as `½`, `②` or a keycap emoji (`1️⃣`) are not converted and stay invalid.
- The pairing-code field and its submit button share one input rule: a valid edit of up to six
  supported digits (including a leading zero or a mix of the supported forms) is normalised and
  accepted; a paste containing an unsupported character or more than six digits is refused as a
  whole, leaving the previous code in place and showing the existing invalid-code message.
- The pairing-code field is backed by a UIKit text field so the visibly edited text always matches
  the accepted ASCII code in reading order, including the Arabic RTL layout; invalid or overlong
  edits are refused before they appear in the field.
- No new user-visible copy and no Bureau review required; the iPhone unit tests add fourteen cases
  covering PIN validation, hashing, storage, claim payload, partial typing, deletion, leading zero,
  mixed supported forms, refused mixed pastes, refused overlong pastes, refused keycap emoji in both pairing code and PIN, and the simulator UI
  regression `PairingCodeFieldTests` checks the visible editing text in English and Arabic, and
  `PinSetupSeededTests` checks Arabic-Indic PIN entries reach both masked fields and the weak/mismatch
  refusals.
