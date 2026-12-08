### Parent app — remove a paired device
- Each device card now offers Remove device behind an explicit scrollable confirmation dialog (with bidi-isolated device names), calls the existing `DELETE /v1/devices/:id` endpoint, refreshes the family, and reports success or a permission refusal in English and Arabic (#539).
- Moved the battery chip into a responsive `Wrap` alongside the last-seen label below the device `ListTile` so the fixed-width overflow menu never overflows at `320 px` and `3.1×` text scale.
- The customer guide documents removal and marks gap G6 closed. Widget tests cover confirmation/removal, cancellation, permission refusal, Arabic confirmation, and `320×568` at `3.1×` text scale in EN and AR.
