### Parent app — consent is recorded as the parent's declaration (#1291)
- "Give consent again" and "Renew consent" on the consent screen no longer ask the parent to pick a method
  (text message, knowledge questions, face match, credit card). None of those checks ever ran. The dialog now
  shows the same tick-box as adding a child, "I'm this child's parent or legal guardian.", unticked; the confirm
  button stays off until it is ticked (a screen reader is told why), and the record is sent as
  `checkbox_attestation`.
- The old add-child dialog (used only when the new add-child screen is switched off) gets the same tick-box in
  place of the picker.
- Every consent record now reads "Declared by parent" as its method, in the current record and in the history,
  including older records stored as `sms_plus`, `kba`, `face_match` or `credit_card`. Display only: stored rows
  are not rewritten, and the server keeps accepting the old values so older app builds keep working.
- Strings: new `consentDeclaredByParent`, reworded `consentRegrantNotice`, and the four `consentMethod*` method
  labels removed, in all 7 languages. The shared widget `ConsentStep` and `kConsentMethods` are replaced by
  `GuardianDeclaration`. Tests: `consent_declaration_1291_test.dart` (5 behaviour rows, 24 frame rows) and updated
  rows in `consent_test.dart`, `content_safety_test.dart`, `widget_screens_test.dart`,
  `rid_family_region_test.dart`, `prb_layout_matrix_test.dart` and `add_child_p04_screen_test.dart`.
