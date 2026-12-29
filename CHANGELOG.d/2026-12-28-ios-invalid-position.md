### Fixed
- iPhone: a position that the phone itself calls invalid is no longer sent. Before, it went out with an accuracy of 0 m, as if it
  were the most exact one. Locate takes the last good position under five minutes old instead, or says that none is available.
