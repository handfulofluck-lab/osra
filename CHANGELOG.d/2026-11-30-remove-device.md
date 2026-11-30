### Parent app — remove a paired device
- Each device card now offers Remove device behind an explicit confirmation, calls the existing `DELETE /v1/devices/:id` endpoint, refreshes the family, and reports success or a permission refusal in English and Arabic (#539).
- The customer guide documents removal and marks gap G6 closed. Widget tests cover confirmation/removal, cancellation, permission refusal, and the 320 px Arabic layout.
