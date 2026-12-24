### Parent app — time limits read in full words (#1557)
- The Daily and Weekend limit titles, both slider bubbles, their screen-reader values, and each app's limit now say "6 hours and 10 minutes", "4 hours and 30 minutes", "1 hour" or "45 minutes", never "270 min".
- English uses singular/plural; Arabic uses the Bureau's dual and plural forms (ساعتان، 3 ساعات، دقيقتان). New keys: `durationMinutes`, `durationHours`, `durationHoursMinutes`, `dailyLimitDuration`, `weekendLimitDuration`.
