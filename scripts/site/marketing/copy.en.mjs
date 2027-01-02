// English words of the marketing pages. Every product claim here is taken from text that is already true of the
// shipped code and reviewed: docs/store/play/store-listing-text.md (Play listing) and site/privacy/. The alert and the
// advice in "alert" are the parent app's own strings (apps/parent-app/lib/l10n/app_en.arb). Change a claim here only
// when the product changes, and keep site/ar/ (copy.ar.mjs) in step through the Arabic Language Bureau.
export default {
  lang: "en",
  dir: "ltr",
  root: "/",
  other: { href: "/ar/", label: "العربية", lang: "ar" },
  beta: "mailto:support@osratech.com?subject=OSRA%20beta",
  nav: { menu: "Menu", features: "Features", how: "How it works", guide: "Guide", help: "Help", pricing: "Prices", download: "Download", join: "Join the beta", skip: "Skip to content", site: "Site" },

  title: "OSRA: protect your child online, from morning to night",
  description: "OSRA helps parents protect children online: early alerts from our own AI when a chat looks worrying, a web filter, fair screen time, location and SOS. Visible to your child, in seven languages.",

  hero: {
    h1: "Their day starts online. Your protection should too.",
    lede: "Friends, homework and games live on the phone now. So do strangers, cruel messages and harmful links. OSRA stands by your child from morning to night, and can warn you early.",
    primary: "Join the beta",
    secondary: "See an ordinary day",
    fine: "Coming soon for Android and iPhone. Windows and Mac coming soon in Q1 2027.",
    parentAlt: "OSRA on a parent's phone: Maya asks to open a game, one safety alert is waiting, and Maya's card says she is at school.",
    kidsAlt: "OSRA Kids on Maya's phone: 50 minutes left today, a button to ask for more time, and what her parents can see.",
  },

  worries: {
    h2: "You can't be beside them on every screen",
    lede: "But these are the questions that stay with you. OSRA helps you answer them.",
    rows: [
      { q: "Did she get there safely?", icon: "pin", a: "Save places such as school and home, and get an alert when your child arrives or leaves. Need to know now? Ask their phone for its location." },
      { q: "Is someone hurting her in a chat?", icon: "chat", a: "In supported chat and social apps on Android, OSRA checks the text on screen for signs of bullying, grooming and self-harm, and alerts you. Not available in every country yet." },
      { q: "One wrong link is all it takes.", icon: "globe", a: "A link in a game or from a friend can lead to gambling, pornography or another harmful site. On Android, once the web filter is set up, 13 kinds of sites are blocked from the start, whoever sent the link. On iPhone, you block single sites." },
      { q: "Asleep. And so can you be.", icon: "moon", a: "Set a bedtime, and their apps rest until morning. The ones you always allow stay open." },
      { q: "Help is one button away.", icon: "sos", a: "One SOS button in OSRA Kids sends you an alert, with the phone's location when it is available. No internet? OSRA Kids keeps the SOS and tries again when the phone is back online, for up to 24 hours." },
    ],
  },

  day: {
    h2: "Clear limits. Real free time.",
    lede: "Agree on the rules together, so everyone knows what to expect. Here is a school day with OSRA.",
    note: "An example day. You choose the times and the rules.",
    hours: ["00:00", "07:00", "08:00", "15:00", "17:00", "19:00", "21:00", "24:00"],
    bands: { sleep: "Bedtime", school: "School hours", free: "Free time", home: "Homework" },
    moments: [
      { time: "07:50", title: "Maya arrives at school", text: "You get a place alert. No need to call and ask.", who: "you" },
      { time: "15:10", title: "Friends, games, videos", text: "Free time is hers. OSRA stays in the background.", who: "child" },
      { time: "19:20", title: "“Can I have 30 more minutes?”", text: "On Android, Maya asks from her phone and you answer from yours, in one tap.", who: "both" },
      { time: "21:00", title: "Bedtime", text: "Her apps close until morning.", who: "both" },
    ],
  },

  room: {
    h2: "They grow up with it, not against it",
    lede: "Rules feel fairer when you can see them. So OSRA Kids is made for your child too.",
    items: [
      { title: "They see their own time", text: "What is left today and what comes next, so the end of screen time is no surprise." },
      { title: "They can ask", text: "For more time, or for an app you have blocked. The answer is yours." },
      { title: "They know what you see", text: "OSRA Kids shows your child what is shared with you. It never hides on their phone." },
    ],
    alt: "OSRA Kids home screen, called My day: 50 minutes left, homework at 17:00, bedtime at 21:00, and buttons to call a parent or send an SOS.",
  },

  // Two published facts and nothing else. Each links to its source.
  need: {
    h2: "You taught them to cross the road. Who walks with them online?",
    lede: "Protecting a child online is part of being a parent today. You don't have to do it alone.",
    facts: [
      { n: "1 in 6", text: "school-aged children experiences cyberbullying.", source: "WHO Europe, 44 countries and regions, March 2024", href: "https://www.who.int/europe/news/item/27-03-2024-one-in-six-school-aged-children-experiences-cyberbullying--finds-new-who-europe-study" },
      { n: "Over 40%", text: "of cases in which technology was used to sexually exploit or abuse a child were never shared with anyone.", source: "UNICEF, 21 countries, September 2026", href: "https://www.unicef.org/press-releases/1-5-children-across-21-countries-have-experienced-tech-facilitated-sexual" },
    ],
  },

  ai: {
    h2: "Our own AI. Built for one job: spotting signs of danger to a child early.",
    lede: "Nobody can read along in every chat. OSRA's own model looks for the signs of bullying, grooming and self-harm, and OSRA alerts you when something looks wrong.",
    items: [
      { title: "Our own model", text: "Trained and run by OSRA for one job, not a general chatbot. The messages it checks are not sent to another company's AI." },
      { title: "Seven languages", text: "English, Arabic, Turkish, Urdu, Indonesian, Malay and French, with common chat spellings and Arabic in Latin letters." },
      { title: "It keeps getting better", text: "We keep training and testing it. When an improvement is ready, it reaches your family with an update, at no extra cost." },
      { title: "Your messages stay yours", text: "No family's messages are used for training today. Where the law allows optional training, it needs your separate yes, and the conditions for country, age and everyone in the chat must be met. It is not offered in the EEA, the UK or the US." },
    ],
    fine: "A help, not a guarantee: it can miss a message or get one wrong. It checks supported apps on a child's Android phone. Not available in every country yet.",
  },

  alert: {
    h2: "Found early, it can stay a conversation.",
    lede: "Children often keep it to themselves. An alert gives you the chance to step in before it grows, and OSRA helps you find the first words.",
    cardLabel: "Safety alert",
    cardTitle: "Possible cyberbullying",
    cardMeta: "Maya · just now",
    coach: "Listen without interrupting; thank them for telling you.",
    coachNote: "From the advice in the OSRA app",
    facts: [
      { title: "Alerts, not transcripts", text: "You see a short excerpt of what raised the concern. You don't get a copy of every conversation." },
      { title: "Not a collection of chats", text: "Chat text that raises no concern is not kept on our servers." },
      { title: "You know your child", text: "The check can be wrong. Your conversations with your child matter most." },
    ],
  },

  control: {
    h2: "One app for the whole family's rules",
    lede: "Set them from your phone. Change them whenever life changes.",
    rules: { title: "Rules that follow your week", text: "Daily limits, bedtime, school hours and routines such as homework. Each has its own times, and each can be switched off.", alt: "The Edit rules screen: daily limit, bedtime, school hours, web filter, apps and routines." },
    web: { title: "A safer web from day one", text: "On Android: site categories, single sites, SafeSearch and YouTube Restricted Mode. The filter runs on your child's phone.", alt: "The Web filter screen, with 13 recommended categories blocked." },
    small: [
      { icon: "bolt", title: "Act in the moment", text: "Lock the phone, pause the internet or make the phone ring, and see when the phone confirms it. On Android, you can also give extra time." },
      { icon: "apps", title: "App by app", text: "On Android: block one app, limit another, keep a third always open. You get an alert when a new app is installed." },
      { icon: "family", title: "Parent together", text: "Invite the other parent, or a guardian whose permissions you choose. Each has their own login." },
      { icon: "shield", title: "Hard to switch off", text: "On Android, a parent PIN protects OSRA Kids, and you get an alert if protection is turned off." },
    ],
  },

  trust: {
    h2: "Your family's life is not our product",
    lede: "You are trusting us with something precious. This is what we do with that trust.",
    items: [
      { icon: "noad", title: "No ads, no selling data", text: "OSRA shows no ads, and we do not sell your family's data." },
      { icon: "eu", title: "Stored in the EU", text: "Family data is stored in Frankfurt, Germany." },
      { icon: "clock", title: "Not kept forever", text: "Location history is deleted after 30 days, and message excerpts after 90." },
      { icon: "lang", title: "In your language", text: "English, Arabic, Turkish, Urdu, Indonesian, Malay and French." },
    ],
    link: "Read our privacy policy",
  },

  pricing: {
    title: "OSRA plans and prices",
    description: "Two plans for OSRA: Family and Family Plus, by the month or by the year. 14 days free, without a payment method.",
    h1: "Small price. Whole family.",
    h2: "Two plans. Choose by family size.",
    short: "Start with 14 days free, without a payment method. Plans start with the launch.",
    link: "See plans and prices",
    per: "a month for the first 3 months", until: "Launch prices for families that subscribe by 30 April 2027. The devices are your children's devices. Your own phone doesn't count.",
    free: {
      h2: "How the first 14 days work",
      items: [
        { title: "Start without a card", text: "Create your family and use OSRA for 14 days. We don't ask for a payment method." },
        { title: "Then you decide", text: "Choose a plan at any time. Nothing is charged by itself. Without a subscription, all OSRA protection pauses, including SOS and Ring. A locked phone unlocks. Normal and emergency calls still work. Your family, paired devices and rules stay." },
        { title: "You pay in the app", text: "Through Google Play or the App Store, by the month or by the year. The store shows the price in your own currency, and you cancel there too." },
        { title: "In the United States", text: "A child under 13 can be added once you have a plan, not during the free days." },
      ],
    },
    fair: {
      h2: "Good to know before you choose",
      items: [
        { title: "Family has to fit", text: "You can choose Family in the app once your children and their devices fit it. If you have more, choose Family Plus, or remove some first." },
        { title: "Switching down in the store", text: "If you have more than Family covers, OSRA warns you and you choose who stays. After 7 days the rest pauses. If you don't choose, the children and devices you added first stay." },
        { title: "When a plan ends", text: "Without a subscription, all OSRA protection pauses, including SOS and Ring. A locked phone unlocks. Normal and emergency calls still work. Your family, paired devices and rules stay. We warn you before it happens." },
      ],
    },
    both: { h2: "The plans differ only in size", lede: "Family is made for most homes. Family Plus is there when yours has more children or more devices." },
    plans: [
      { name: "Family", price: "US$0.99", then: "Then US$1.49 a month.", year: "Or by the year: US$10.49 for the first year, then US$15.99 a year.", fits: "Up to 3 children and 5 devices.", alt: "Three children in front of a house." },
      { name: "Family Plus", price: "US$1.69", then: "Then US$2.49 a month.", year: "Or by the year: US$17.49 for the first year, then US$26.49 a year.", fits: "Up to 10 children and 40 devices.", alt: "Ten children in front of a house." },
    ],
  },

  platforms: {
    h2: "What works on which phone",
    lede: "Each system allows different things. We would rather tell you now.",
    items: [
      { icon: "android", title: "Android", status: "Coming soon", cls: "", lines: ["Everything on this page", "Android 8.0 or later", "Parent app and OSRA Kids", "Full edition of OSRA Kids: coming soon in Q1 2027"] },
      { icon: "phone", title: "iPhone and iPad", status: "Coming soon", cls: "", lines: ["App blocking and bedtime, through Apple's Screen Time", "Location, requests and SOS", "Extra time from your phone: not yet", "Single sites can be blocked", "No chat checks on a child's iPhone", "Parent app and OSRA Kids"] },
      { icon: "windows", title: "Windows", status: "Coming soon in Q1 2027", cls: "later", lines: ["OSRA Kids for your child's PC", "What it can do differs from a phone"] },
      { icon: "laptop", title: "Mac", status: "Coming soon in Q1 2027", cls: "later", lines: ["OSRA Kids for your child's Mac"] },
    ],
    link: "See all downloads",
  },

  how: {
    h2: "Set up one step at a time",
    lede: "The app shows you each step. Do it together with your child, and tell them why.",
    steps: [
      { title: "Install two apps", text: "OSRA on your phone. OSRA Kids on each phone or tablet your child uses." },
      { title: "Pair with a code", text: "Scan the code on your phone with your child's phone, then tap Allow on yours." },
      { title: "Agree on the rules", text: "Choose limits, bedtime and web filter. They follow your child to each of their devices, as far as each device allows." },
    ],
    link: "Read the full guide",
  },

  faq: {
    h2: "Questions parents ask",
    items: [
      { q: "Will my child know OSRA is there?", a: "Yes. The OSRA Kids icon stays on their phone, and the app shows them what is shared with you. We recommend telling them what it does and why. OSRA is for parents and legal guardians supervising their own children, and must not be installed on anyone else's phone." },
      { q: "Does OSRA read my child's messages?", a: "On Android, it checks the text on screen in supported chat, social, video and game apps for warning signs. You can switch off any of these apps. When something raises a concern, you see an alert and a short excerpt, kept encrypted. OSRA Kids from Google Play does not read SMS or call logs." },
      { q: "Will it block things my child needs?", a: "You choose. Keep school apps always open, allow a site the filter blocks, or give extra time for one evening. Your child can ask you from their own phone." },
      { q: "When can I get OSRA, and what does it cost?", a: "A closed beta is coming soon on Android and iPhone. Email us to join it. At launch there are two plans, after 14 days free. Family costs US$0.99 a month for the first 3 months, then US$1.49. Family Plus costs US$1.69 a month for the first 3 months, then US$2.49. These launch prices are for families that subscribe by 30 April 2027. You buy inside the app, through Google Play or the App Store." },
      { q: "Can two parents use it?", a: "Yes. The family owner invites the other parent, or a guardian and chooses their permissions. Each has their own login." },
      { q: "How do I delete my account?", a: "From the parent app, or by email. Everything is described on our delete account page." },
    ],
  },

  closing: { h2: "Be there, even when you can't be next to them.", lede: "Join the closed beta. Tell us which phones your family uses, and we will send you an invitation.", primary: "Join the beta", secondary: "See plans and prices" },

  foot: {
    tagline: "Safe devices, peaceful homes.",
    product: "Product", support: "Support", legal: "Legal", follow: "Follow OSRA",
    links: {
      features: "Features", how: "How it works", download: "Download", guide: "Guide",
      email: "support@osratech.com", del: "Delete your account", privacy: "Privacy policy", terms: "Terms of use",
    },
    copy: "© 2027 OSRA",
    notAffiliated: "OSRA is not affiliated with the apps it helps you supervise.",
  },

  download: {
    title: "Download OSRA",
    description: "Get the OSRA parent app and OSRA Kids for Android, iPhone, Windows and Mac.",
    kicker: "Closed beta · Coming soon",
    h1: "Download OSRA",
    lede: "Two apps work together: OSRA on your phone, and OSRA Kids on each device your child uses. You pay inside the app. There are two plans, by family size.",
    soon: "Coming with the beta",
    parent: { title: "OSRA", sub: "The parent app, for your phone", text: "Set rules, see where your child is, and get alerts." },
    kids: { title: "OSRA Kids", sub: "For each phone or tablet your child uses", text: "Applies your rules on the device, always visibly." },
    play: "Google Play", appstore: "App Store", getOn: "Get it on", downloadOn: "Download on the",
    computers: { h2: "Computers", lede: "OSRA Kids for your child's computer, downloaded from this site." },
    windows: { title: "OSRA Kids for Windows", status: "Coming soon in Q1 2027", text: "Your rules on your child's PC." },
    mac: { title: "OSRA Kids for Mac", status: "Coming soon in Q1 2027", text: "Your rules on your child's Mac." },
    beta: { h2: "Want to be first?", lede: "Email us to join the beta. Tell us which phones and computers your family uses.", button: "Join the beta" },
    safe: { h2: "Only download OSRA from here", text: "Genuine OSRA apps come only from Google Play, the App Store and osratech.com. Never install OSRA from a link someone sends you." },
  },

  install: {
    title: "Install OSRA Kids",
    description: "Install OSRA Kids on the phone or tablet your child uses, and pair it with your phone.",
    h1: "Install OSRA Kids",
    lede: "Open this page on the phone or tablet your child uses.",
    steps: [
      { title: "Install the app", text: "Get OSRA Kids from the store below." },
      { title: "Scan the code", text: "Open OSRA Kids, tap “Scan QR code” and point the camera at the code in the OSRA app on the parent's phone. Then tap “Confirm and pair”." },
      { title: "Allow the device", text: "On the parent's phone, check that it names this device and tap “Allow”." },
    ],
    link: "Read the full guide",
  },

  help: {
    title: "Help: fix common problems with OSRA",
    description: "Six common problems with OSRA on a child's Android phone or iPhone, and what to do about each.",
    h1: "Stuck? We'll pull you out.",
    lede: "Six common problems and what to do about them.",
    write: { h2: "Still stuck? Write to us.", text: "Tell us which phones you use and what you see on the screen. Please don't send passwords, PINs or codes." },
  },

  guide: {
    title: "OSRA guide: set up and everyday use",
    description: "Set up OSRA on your phone and your child's Android phone or iPhone, step by step, and use it every day.",
    h1: "Set it up together, once.",
    lede: "Keep both phones beside you and your child next to you. OSRA leads you from one step to the next.",
    jump: [["setup", "Set up"], ["daily", "Every day"], ["devices", "More devices"], ["help", "If you get stuck"]],
    which: "Which phone does your child use?", android: "Android", iphone: "iPhone",
    who: { p: "On your phone", k: "On your child's phone" },
    stages: { first: "Create your family", switches: "Turn on what OSRA Kids needs", pair: "Connect the two phones", rules: "Finish together" },
    alts: {
      first: "OSRA on a parent's phone, beside a small house.", switches: "OSRA Kids on a child's phone, beside three switches that are on.",
      pair: "The parent's phone shows a code, the child's phone stands beside it.", rules: "The parent's rules and web filter on two phones.",
    },
    daily: {
      h2: "Small habits that help every day",
      items: [
        ["Talk first", "Tell your child what OSRA does and why. OSRA Kids never hides on their phone."],
        ["Add a routine", "Homework first, games later. Put the school app on “Always allowed”."],
        ["Save your places", "Save home and school. OSRA alerts you when your child arrives or leaves."],
        ["Warn before you lock", "On Android, choose 15 or 30 minutes, so they can finish what they are doing."],
        ["Give bonus time", "On Android: homework done? Add time for today without changing the rules."],
        ["Try SOS once", "Show your child the SOS button in OSRA Kids and try it together."],
        ["Protect your account", "Turn on two-step verification, and keep the parent PIN to yourself."],
        ["Invite the other parent", "Open “Parents”, then tap “Invite member”. You don't need to pair the devices again."],
        ["Get a weekly summary", "Turn on “Weekly email digest” to see the week at a glance."],
      ],
    },
    sent: {
      h2: "Know when it has arrived",
      lede: "Ring, lock, pause or stop the internet on one phone. OSRA shows how far your command has got.",
      items: [["Pending", "Sent. The phone has not picked it up yet, for example because it is offline."], ["Delivered", "The phone received it and is carrying it out."], ["Confirmed by device", "Done on the phone."]],
    },
    more: {
      h2: "One child, many devices",
      lede: "Make one profile per child, not per device. To add a phone or tablet, open your child and tap “Pair a device” in “Overview”. Every device needs its own code.",
      items: [["Follows your child to every device", "Blocked apps, bedtime, school hours and web filter, as far as each device allows."], ["Belongs to one device", "Lock, ring and pause internet. The daily limit counts on each device separately, and the parent PIN is set on each."]],
    },
    stuck: { h2: "Something not working?", text: "Six common problems and how to fix them, for Android and for iPhone.", button: "Fix a problem" },
    leave: {
      h2: "You can stop at any time",
      items: [["Withdraw consent", "You can do this for each child. OSRA then stops working on that child's devices, SOS included."], ["Remove OSRA Kids", "On Android, you need your parent PIN to remove it. On iPhone, the PIN does not guard removal."], ["Delete everything", "Delete your account and your family's data from the app or by email."]],
    },
    videos: {
      play: "Play the video",
      note: "Plays from YouTube. When you press play, Google receives your IP address and can store data on your device.",
      policy: "Google's privacy policy",
      setup: "Set up OSRA, step by step",
      family: "Your family, children and devices",
      problems: "Fix common problems",
      tips: "Best practices and tips",
    },
  },
};
