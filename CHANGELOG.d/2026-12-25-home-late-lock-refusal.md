### Parent app: Home tells the parent when a device refuses the lock later (#627)
- When a device refuses a Lock or an Unlock after the parent has tapped it, or never gets it, Home shows a line with the reason under the buttons for a day, or until the next Lock or Unlock. Before, the button changed back without a word.
- An Unlock that wasn't needed any more, because the phone was opened with the parent PIN, isn't shown as "Expired" there. One that ran out by itself is.
