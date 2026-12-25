### Changed
- **OSRA asks for a child's full date of birth (#1372).** Adding a child and correcting a child use a calendar, and
  the server refuses a new child without a full date. The under-13 rule in the US and the end of protection now
  apply on the birthday itself, not on 1 January. An older parent app that sends only a year gets an error and has
  to be updated.
- The consent record keeps the age group on the day of consent. The date itself stays out of logs, analytics, AI
  prompts and the child's phone.
- A corrected date that would end protection is refused at first and changes nothing, so a typing mistake cannot switch
  it off. The app then asks the family owner whether the date is right and says that OSRA, with SOS, ends for the child.
  Only the owner can confirm it, and the other parents get an alert that they cannot turn off.
- When the server filled in a time zone that ends OSRA for a child, the alert and the email now say that OSRA has stopped
  and ask the family owner to check the time zone. The other parents read that the owner is asked.
- Protection that started again: when the owner puts the time zone right, every parent sees "OSRA protection is on again". A device that hasn't come back since is shown as not protected yet, on Home, the child's page and Permissions, in place of "Online" or "protected". An iPhone stays there until Screen Time is allowed again.
