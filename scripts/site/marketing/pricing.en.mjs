// English words of the Pricing page (/pricing/), built for the .run design language (#2659).
// Every billing, trial and plan claim matches shipped code, Karim's confirmed decisions (osra#617#8301659562,
// sec#293#8302043460), and Payments thread's six checks (sec#293#8302138561).
// All price figures live in PRICES below so Monday's store-step check changes one place only.
export const PRICES = {
  offerUntil: "30 April 2027",
  family: {
    children: 3,
    devices: 5,
    monthlyLaunch: "US$0.99",
    monthlyFull: "US$1.49",
    yearlyLaunch: "US$10.49",
    yearlyFull: "US$15.99",
  },
  plus: {
    children: 10,
    devices: 40,
    monthlyLaunch: "US$1.69",
    monthlyFull: "US$2.49",
    yearlyLaunch: "US$17.49",
    yearlyFull: "US$26.49",
  },
};

export default {
  title: "OSRA plans and prices",
  description:
    "Start with 14 free days in every country — no payment method needed and nothing charged automatically. Two simple family plans with the same safety features in both.",

  hero: {
    h1: "Two plans. Every safety feature in both.",
    lede: "Start with 14 free days in every country — no payment method needed and nothing charged automatically. Only the number of children and children's devices changes between the two plans.",
    status: "In-app purchase only · Coming soon on Google Play and the App Store",
    colLaunch: "Launch price",
    colFull: "Standard price",
    tiers: [
      {
        plate: "plan1-m",
        alt: "One house with three marbles in front of it.",
        name: "Family",
        children: `Up to ${PRICES.family.children} children`,
        devices: `Up to ${PRICES.family.devices} children's devices`,
        rows: [
          {
            kind: "Monthly",
            launchPrice: PRICES.family.monthlyLaunch,
            launchSub: "per month, first 3 months",
            fullPrice: PRICES.family.monthlyFull,
            fullSub: "per month after",
          },
          {
            kind: "Yearly",
            launchPrice: PRICES.family.yearlyLaunch,
            launchSub: "first year",
            fullPrice: PRICES.family.yearlyFull,
            fullSub: "per year after",
          },
        ],
        note: "For most families, across Android, iPhone and iPad — plus Windows and Mac when they arrive in Q1 2027.",
      },
      {
        plate: "plan2-m",
        alt: "Two houses side by side with ten marbles in front of them.",
        name: "Family Plus",
        children: `Up to ${PRICES.plus.children} children`,
        devices: `Up to ${PRICES.plus.devices} children's devices`,
        rows: [
          {
            kind: "Monthly",
            launchPrice: PRICES.plus.monthlyLaunch,
            launchSub: "per month, first 3 months",
            fullPrice: PRICES.plus.monthlyFull,
            fullSub: "per month after",
          },
          {
            kind: "Yearly",
            launchPrice: PRICES.plus.yearlyLaunch,
            launchSub: "first year",
            fullPrice: PRICES.plus.yearlyFull,
            fullSub: "per year after",
          },
        ],
        note: "For larger families or households with phones, tablets and computers for every child.",
        featured: true,
      },
    ],
    offerTitle: `Launch prices until ${PRICES.offerUntil}`,
    offerText: `Families that subscribe by ${PRICES.offerUntil} pay the launch price for the first 3 months (monthly) or first year (yearly), then renew at the standard price shown beside it unless cancelled. The launch price can be used once. Parents' own phones do not count towards the device limit.`,
    changeDown:
      "You can change to Family once your children and their devices fit it.",
    taxNote:
      "Prices are shown in US dollars. Subscriptions are bought inside the OSRA parent app through Google Play or the App Store — never on this website. Before you pay, the store shows the final price in your own currency with any tax.",
  },

  trial: {
    h2: "Start with 14 days free",
    lede: "Your free days start when you confirm your email address. You don't need a payment method, and nothing is charged automatically.",
    bar: {
      free: "14 free days",
      check: "Day 14: no charge",
      after: "Subscribe or pause",
    },
    steps: [
      {
        label: "Day 1",
        title: "Confirm your email",
        text: "Your 14 free days start as soon as you confirm your email address. Pair your children's phones and try the rules together.",
      },
      {
        label: "Days 1 to 14",
        title: "Try OSRA with no card",
        text: "Every day the app shows how many free days are left. Subscribe at any time, or wait until the 14 days end.",
      },
      {
        label: "After day 14",
        title: "Nothing is charged automatically",
        text: "Without a subscription, all OSRA protection pauses, including SOS and Ring. A locked phone unlocks. Normal and emergency calls still work. Your family, paired devices and rules stay.",
      },
    ],
    usNote: "United States: children under 13 are not included in the 14 free days.",
  },

  included: {
    h2: "The plans differ only in size",
    lede: "Both plans include the exact same protection — nothing is held back for a higher tier.",
    items: [
      {
        title: "All your children's devices together",
        text: "Covers Android phones, iPhones and iPads up to your plan's limit — plus Windows and Mac computers when they arrive in Q1 2027.",
      },
      {
        title: "Two parents, no extra charge",
        text: "Invite a co-parent or legal guardian at no extra cost. Parents' own phones do not count towards the device limit. Only the family owner can subscribe or change the plan.",
      },
      {
        title: "Screen time, app rules and web safety",
        text: "Daily limits, bedtime, school hours, routines, app blocking and web filtering, within what each operating system allows.",
      },
      {
        title: "Location, saved places and SOS",
        text: "Saved places, Locate now, and one-tap SOS. No internet? OSRA Kids keeps the SOS and tries again when the phone is back online, for up to 24 hours.",
      },
      {
        title: "Chat safety alerts where available",
        text: "On supported Android apps with your consent. Not available on a child's iPhone. Not available in every country yet.",
      },
      {
        title: "No ads and no selling data",
        text: "Your subscription pays for OSRA. We show no ads and do not sell your family's data.",
      },
    ],
  },

  billing: {
    h2: "Clear rules on billing and cancelling",
    lede: "No tricks to keep you subscribed, and no surprise charges.",
    rows: [
      {
        q: "How to cancel",
        a: "Cancel at any time in Google Play (on Android) or in your Apple Account subscriptions (on iPhone). Cancellation stops future renewal, and your family stays protected until the end of the period you already paid for.",
      },
      {
        q: "Deleting your account does not cancel billing",
        a: "Google Play or the App Store handles your subscription, so deleting your OSRA account does not stop renewal. Cancel your subscription in the store first so you are not charged again.",
      },
      {
        q: "No free plan after the 14 days",
        a: "Without a subscription, all OSRA protection pauses, including SOS and Ring. A locked phone unlocks. Normal and emergency calls still work. Your family, paired devices and rules stay so you can resume if you subscribe later.",
      },
      {
        q: "Android and iPhone in the same family",
        a: "One subscription covers both platforms. Subscribe once on either phone — a plan bought on Google Play works on an iPhone parent app too, and vice versa. Manage it in the store where you bought it.",
      },
    ],
  },

  faq: {
    h2: "Questions about pricing",
    termsPrefix: "Full billing terms are in ",
    termsLink: "Section 7 of our Terms of use",
    items: [
      {
        q: "Do I need a payment method for the 14 free days?",
        a: "No. Your 14 free days start when you confirm your email address. You do not enter a card or payment method, and nothing is charged automatically when they end.",
      },
      {
        q: "What happens if I subscribe before my 14 free days end?",
        a: "Your paid subscription starts that day and the remaining free days end. The app tells you this before you confirm.",
      },
      {
        q: "What is the difference between Family and Family Plus?",
        a: `Both plans include the same protection features. Family covers up to ${PRICES.family.children} children and ${PRICES.family.devices} children's devices (${PRICES.family.monthlyLaunch} a month for the first 3 months, then ${PRICES.family.monthlyFull}; or ${PRICES.family.yearlyLaunch} for the first year, then ${PRICES.family.yearlyFull}). Family Plus covers up to ${PRICES.plus.children} children and ${PRICES.plus.devices} children's devices (${PRICES.plus.monthlyLaunch} a month for the first 3 months, then ${PRICES.plus.monthlyFull}; or ${PRICES.plus.yearlyLaunch} for the first year, then ${PRICES.plus.yearlyFull}). Launch prices apply once to families that subscribe by ${PRICES.offerUntil}.`,
      },
      {
        q: "Is there a free plan after the 14 free days?",
        a: "No. Without a subscription, all OSRA protection pauses, including SOS and Ring. A locked phone unlocks. Normal and emergency calls still work. Your family, paired devices and rules stay.",
      },
      {
        q: "How do refunds work?",
        a: "Google Play or the App Store processes your payment, so refunds follow the store's rules and applicable consumer law. See Section 7 of our Terms of use for full billing terms.",
      },
    ],
  },

  closing: {
    primary: "See downloads",
    secondary: "Join the beta",
  },
};
