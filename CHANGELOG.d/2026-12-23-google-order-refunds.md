### API — a Google refund of an earlier month no longer ends the paid month (osra-security#230)
- A refund is matched to the order it names. Only a refund of the current order ends the plan, and a later paid month gives it again.
- If Google Play cannot be asked which order is current, the plan stays on, the refund is kept (migration `0082_unanswered_refunds`) and asked about again. After 24 hours without an answer an alarm rings.
- Refunding a later month than the one we know moves the record to that month, so an old message about the earlier one never brings the plan back.
- A month paid while Google is being asked stays, and Google is asked again. A refund that names no order no longer waits for ever when no family has the purchase.
- After a restore from a backup every running Google plan is asked about again, so one that Google ended meanwhile ends again. It needs the switch of the re-check (`PLAY_RECHECK_ENABLED`).
