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
  nav: { features: "Features", how: "How it works", guide: "Guide", download: "Download", join: "Join the beta", skip: "Skip to content", site: "Site" },

  title: "OSRA: let them explore, stay close",
  description: "OSRA helps parents keep children safe on their phones while leaving them room to grow: alerts when a chat looks worrying, fair screen time, web filter, location and SOS. Visible to your child, in seven languages.",

  hero: {
    h1: "Let them explore. Stay close.",
    lede: "Friends, learning, games: there is so much good on a phone. OSRA helps you guard your child against the dangers that come with it, and can alert you when something looks wrong.",
    primary: "Join the beta",
    secondary: "See an ordinary day",
    fine: "Coming soon for Android, iPhone and Windows. Mac in 2027.",
    parentAlt: "OSRA on a parent's phone: Maya asks to open a game, one safety alert is waiting, and Maya's card says she is at school.",
    kidsAlt: "OSRA Kids on Maya's phone: 50 minutes left today, a button to ask for more time, and what her parents can see.",
  },

  worries: {
    h2: "You can't be beside them on every screen",
    lede: "But these are the questions that stay with you. OSRA helps you answer them.",
    rows: [
      { q: "Did they get there safely?", icon: "pin", a: "Save places such as school and home, and get an alert when your child arrives or leaves. Need to know now? Ask their phone for its location." },
      { q: "Is someone hurting them in a chat?", icon: "chat", a: "In supported chat and social apps on Android, OSRA checks the text on screen for signs of bullying, grooming and self-harm, and alerts you." },
      { q: "What might they stumble on?", icon: "globe", a: "On Android, adult, gambling, drugs and ten more categories of site are blocked from the start. You decide what to add or allow." },
      { q: "Are they still awake?", icon: "moon", a: "Set a bedtime, and their apps rest until morning. The ones you always allow stay open." },
      { q: "Could they reach me if something went wrong?", icon: "sos", a: "One SOS button in OSRA Kids sends you an alert, with the phone's location when it is available." },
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
      { time: "19:20", title: "“Can I have 30 more minutes?”", text: "She asks from her phone. You answer from yours, in one tap.", who: "both" },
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

  alert: {
    h2: "OSRA can tell you when something looks wrong",
    lede: "A cruel message. A stranger who gets too friendly. Children often keep these to themselves. OSRA gives you a chance to notice, and helps you find the first words.",
    cardLabel: "Safety alert",
    cardTitle: "Possible cyberbullying",
    cardMeta: "Maya · just now",
    coachTitle: "If your child is being bullied online",
    coach: "Listen without interrupting; thank them for telling you.",
    coachNote: "From the advice in the OSRA app",
    facts: [
      { title: "Alerts, not transcripts", text: "You see a short excerpt of what raised the concern. You don't get a copy of every conversation." },
      { title: "Not a collection of chats", text: "Chat text that raises no concern is not kept on our servers." },
      { title: "A help, not a guarantee", text: "The check can miss a message or get one wrong. Your conversations with your child matter most." },
    ],
  },

  control: {
    h2: "One app for the whole family's rules",
    lede: "Set them from your phone. Change them whenever life changes.",
    rules: { title: "Rules that follow your week", text: "Daily limits, bedtime, school hours and routines such as homework. Each has its own times, and each can be switched off.", alt: "The Edit rules screen: daily limit, bedtime, school hours, web filter, apps and routines." },
    web: { title: "A safer web from day one", text: "On Android: site categories, single sites, SafeSearch and YouTube Restricted Mode. The filter runs on your child's phone.", alt: "The Web filter screen, with 13 recommended categories blocked." },
    small: [
      { icon: "bolt", title: "Act in the moment", text: "Give extra time, pause the internet, lock the phone or make it ring, and see when the phone confirms it." },
      { icon: "apps", title: "App by app", text: "Block one, limit one, or keep one always open. You hear about it when a new app is installed." },
      { icon: "family", title: "Parent together", text: "Invite the other parent or a guardian. They manage the same children with their own login." },
      { icon: "shield", title: "Hard to switch off", text: "Set a parent PIN to protect OSRA Kids, and get an alert if protection is turned off." },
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

  platforms: {
    h2: "What works on which phone",
    lede: "Each system allows different things. We would rather tell you now.",
    items: [
      { icon: "android", title: "Android", status: "Coming soon", cls: "", lines: ["Everything on this page", "Android 8.0 or later", "Parent app and OSRA Kids"] },
      { icon: "phone", title: "iPhone and iPad", status: "Coming soon", cls: "", lines: ["App blocking and bedtime, through Apple's Screen Time", "Location, requests and SOS", "Single sites can be blocked", "No chat checks on a child's iPhone", "Parent app and OSRA Kids"] },
      { icon: "windows", title: "Windows", status: "Coming soon", cls: "", lines: ["OSRA Kids for your child's PC", "What it can do differs from a phone"] },
      { icon: "laptop", title: "Mac", status: "2027", cls: "later", lines: ["OSRA Kids for your child's Mac"] },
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
      { q: "Does OSRA read my child's messages?", a: "On Android, it checks the text on screen in supported chat, social, video and game apps for warning signs. You can switch off any of these apps. When something raises a concern, you see an alert and a short excerpt, kept encrypted. OSRA Kids from Google Play does not read SMS, call logs or the content of notifications." },
      { q: "Will it block things my child needs?", a: "You choose. Keep school apps always open, allow a site the filter blocks, or give extra time for one evening. Your child can ask you from their own phone." },
      { q: "When can I get OSRA, and what does it cost?", a: "A closed beta is coming soon on Android, iPhone and Windows. Email us to join it. Plans are announced at launch, and you buy inside the app, through Google Play or the App Store." },
      { q: "Can two parents use it?", a: "Yes. The family owner invites a second parent or guardian, who manages the same children with their own login." },
      { q: "How do I delete my account?", a: "From the parent app, or by email. Everything is described on our delete account page." },
    ],
  },

  closing: { h2: "Safe devices, peaceful homes.", lede: "Join the closed beta. Tell us which phones your family uses, and we will send you an invitation.", primary: "Join the beta", secondary: "Read the guide" },

  foot: {
    tagline: "Safe devices, peaceful homes.",
    product: "Product", support: "Support", legal: "Legal", follow: "Follow OSRA",
    links: {
      features: "Features", how: "How it works", download: "Download", guide: "Guide",
      email: "support@osratech.com", del: "Delete your account", privacy: "Privacy policy", terms: "Terms of use",
    },
    copy: "© 2026 OSRA",
    notAffiliated: "OSRA is not affiliated with the apps it helps you supervise.",
  },

  download: {
    title: "Download OSRA",
    description: "Get the OSRA parent app and OSRA Kids for Android, iPhone, Windows and Mac.",
    kicker: "Closed beta · Coming soon",
    h1: "Download OSRA",
    lede: "Two apps work together: OSRA on your phone, and OSRA Kids on each device your child uses. You pay inside the app, and at launch one family plan is planned to cover every device.",
    soon: "Coming with the beta",
    parent: { title: "OSRA", sub: "The parent app, for your phone", text: "Set rules, see where your child is, and get alerts." },
    kids: { title: "OSRA Kids", sub: "For each phone or tablet your child uses", text: "Applies your rules on the device, always visibly." },
    play: "Google Play", appstore: "App Store", getOn: "Get it on", downloadOn: "Download on the",
    computers: { h2: "Computers", lede: "OSRA Kids for your child's computer, downloaded from this site." },
    windows: { title: "OSRA Kids for Windows", status: "Coming soon", text: "Your rules on your child's PC." },
    mac: { title: "OSRA Kids for Mac", status: "2027", text: "OSRA Kids on your child's Mac, when it arrives." },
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
      { title: "Scan the code", text: 'Open OSRA Kids, tap "Scan QR code" and point the camera at the code in the OSRA app on the parent\'s phone. Then tap "Confirm and pair".' },
      { title: "Allow the device", text: 'On the parent\'s phone, check that it names this device and tap "Allow".' },
    ],
    link: "Read the full guide",
  },

  // The apps a family downloads from this site itself. Held back until each has its first release (WEBSITE.md 7.1).
  apps: {
    guide: "Read the full guide",
    android: {
      title: "OSRA Kids Full for Android",
      description: "Download OSRA Kids Full, the OSRA child app for Android that can also watch for danger in calls, texts and message notifications.",
      h1: "OSRA Kids Full",
      lede: "The OSRA Kids app for your child's Android phone, with calls, texts and message notifications added. You choose what is turned on.",
      button: "Download for Android",
      here: "For your child's phone, not yours.",
      there: { title: "Scan this with your child's phone", text: "or open osratech.com/android on it.", link: "Download the file here", alt: "QR code with the address of this page" },
      privacy: "Privacy notice for OSRA Kids Full",
      needs: "Android 8.0 or later. Free to download from osratech.com.",
      adds: {
        title: "What Full adds",
        items: [
          "Message alerts even when the chat app is closed, read from its notifications",
          "Calls and texts, if you allow them: who called or wrote and when, the beginning of each text, and a check of texts for danger",
          "Updates that come straight from OSRA",
        ],
      },
      install: {
        h2: "Install it in five steps",
        lede: "Have your child's phone in your hand and open this page on it. The words can differ a little from phone to phone.",
        before: "Is OSRA Kids from Google Play on this phone? Remove it first, with your parent PIN. Use only one edition, and pair the phone again afterwards.",
        after: 'When OSRA Kids is installed, you can turn "Allow from this source" off for Chrome again.',
        steps: [
          { title: "Download", text: 'On your child\'s phone, tap "Download for Android" on this page.' },
          { title: "Open the file", text: 'When the download finishes, tap "Open".' },
          { title: "Allow Chrome", text: 'If Android asks, turn on "Allow from this source" and go back.' },
          { title: "Install", text: 'Tap "Install". Samsung may stop you here.', link: { to: "samsung", text: "Samsung Auto Blocker" } },
          { title: "Install anyway", text: 'If Google Play Protect warns you, tap "More details", then "Install anyway".' },
        ],
      },
      warn: {
        h2: "Why Android may warn you",
        lede: "Android is careful with every app that doesn't come from Google Play. Here is what you may see.",
        items: [
          { icon: "shield", title: "Google Play Protect", text: "It may say that the app can monitor the phone. That is true: it is what a parental control app does, and why your child can always see it." },
          { id: "samsung", icon: "phone", title: "Samsung Auto Blocker", text: 'It can stop the install, and later the updates too. In Settings, open "Security and privacy", then "Auto Blocker", and turn it off. You can turn it on again afterwards, but then turn it off for each update of OSRA Kids Full.' },
          { icon: "lock", title: "Restricted setting", text: "Android may show this when you turn on accessibility. OSRA Kids then shows you, step by step, how to allow it." },
        ],
      },
      pair: {
        h2: "Then pair it with your phone",
        lede: "You need the OSRA app on your own phone, with your child added.",
        steps: [
          { title: "Scan the code", text: 'Open OSRA Kids on your child\'s phone, tap "Scan QR code" and point the camera at the code on your phone. Then tap "Confirm and pair".' },
          { title: "Allow the phone", text: 'On your phone, check that it names this phone and tap "Allow".' },
          { title: "Turn on what it needs", text: "Set a parent PIN. OSRA Kids then asks for each permission and says why." },
        ],
      },
      versus: {
        h2: "Two editions of OSRA Kids",
        lede: "Google Play limits what a parental control app may read. The edition from Google Play stays within those limits. Full is for parents who want more, and who install it themselves.",
        cols: ["From Google Play", "Full, from this page"],
        rows: [
          ["Location, app limits, bedtime, web filter, SOS", "Yes", "Yes"],
          ["Checks chats on the screen for danger", "Yes", "Yes"],
          ["Checks message notifications", "No", "Yes"],
          ["Calls and texts", "No", "Yes, if you turn them on"],
          ["Updates", "Google Play", "This website"],
        ],
        note: "Calls, texts and the check of message notifications are not available in the United States. The chat check can miss some messages and can be wrong.",
      },
      trust: [
        { icon: "download", title: "Only from osratech.com", text: "Never install OSRA Kids Full from a link or a file somebody sends you. Android refuses an update that OSRA hasn't signed." },
        { icon: "bolt", title: "It stays up to date", text: "OSRA Kids Full looks for updates itself. For some updates Android asks for a tap on your child's phone." },
        { icon: "chat", title: "Talk about it first", text: "OSRA Kids is always visible on the phone. Tell your child what it does and why. It is for your own child, never for another adult." },
      ],
    },
  },

  guide: {
    title: "OSRA guide",
    description: "How to set up OSRA: install the apps, pair your child's devices, set rules, and use location, alerts and SOS.",
    kicker: "Guide",
    h1: "The OSRA guide",
    lede: "Everything you need to set up OSRA and use it every day. Written for the beta; some screens may still change a little.",
    contents: "Contents",
  },
};
