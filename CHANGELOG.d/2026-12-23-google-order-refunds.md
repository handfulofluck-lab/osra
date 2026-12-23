### API — a Google refund of an earlier month no longer ends the paid month (osra-security#230)
- A refund is matched to the order it names. Only a refund of the current order ends the plan, and a later paid month gives it again.
- If Google Play cannot be asked which order is current, the plan stays on, the refund is kept (migration `0082_unanswered_refunds`) and asked about again. After 24 hours without an answer an alarm rings.
