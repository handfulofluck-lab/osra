### Parent app — show device confirmation for child-wide internet controls (#969)

The child card shows when a pause or resume is waiting, when all devices confirm it, and when only some devices confirm it. A request with no device that can still confirm shows an unconfirmed result. Partial and unconfirmed results link to per-device command delivery. Pulling to refresh checks the latest confirmations. The count excludes removed devices and identifies newly paired devices outside the request.
