// Additional English copy for the revamped Download page (/download/).
// Existing verified strings (title, description, h1, parent, kids, play, appstore, getOn, downloadOn,
// computers, windows, mac, beta, safe, hero.fine, how.steps) are read directly from copy.en.mjs.
export default {
  lede: "Two apps work together: OSRA on your phone, and OSRA Kids on each device your child uses. Start with 14 free days, then choose a family plan inside the app.",
  soon: "Coming soon",
  parentReq: "Android 8.0 or later · iPhone",
  kidsReq: "Android 8.0 or later · iPhone and iPad",
  compare: {
    h2: "What each phone allows",
    lede: "Each operating system sets its own rules. Here is what works on your child's device at launch.",
    android: {
      icon: "android",
      title: "Android",
      req: "Android 8.0 or later",
      lines: [
        "Daily and weekend limits, bedtime, school hours and routines",
        "App blocking, per-app limits, always-allowed apps and new-app alerts",
        "13 web filter categories, single sites, SafeSearch and YouTube Restricted Mode",
        "Saved places, Locate now and one-tap SOS",
        "Lock, Pause internet, Extra time and Ring",
        "Chat safety alerts in supported apps with your consent (not available in every country yet)",
      ],
    },
    ios: {
      icon: "phone",
      title: "iPhone and iPad",
      req: "Apple Screen Time · Daily limits need iOS 17.4+ · Ring needs iOS 26+",
      lines: [
        "App blocking and bedtime through Apple's Screen Time",
        "Adult content filter plus up to 50 blocked and 50 allowed sites",
        "Saved places, Locate now and one-tap SOS",
        "Lock (24-hour safety release), Pause apps and sites, and Ring",
        "No chat safety alerts on a child's iPhone",
      ],
    },
    sosNote:
      "No internet? OSRA Kids keeps the SOS and tries again when the phone is back online, for up to 24 hours.",
  },
  q1Note: "OSRA Kids Full, Windows and Mac are coming soon in Q1 2027.",
  computersNote:
    "Covered by the same family plan — no separate purchase. Works best when the parent is an administrator and the child uses a Standard account.",
  windowsReq: "Windows 10 (22H2) and Windows 11",
  macReq: "macOS (Apple Silicon and Intel)",
  after: {
    h2: "After you download",
    lede: "Set up OSRA together with your child so they know what it does and why.",
    picAlt: "OSRA Kids screen showing the child what is shared with parents.",
    pricingLink: "See pricing and the 14 free days",
  },
};
