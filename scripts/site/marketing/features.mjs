// Features page (/features/ and /ar/features/) in the child's-day design (docs/design/WEBSITE.md section 8, no balls).
// Centerpieces OSRA's own AI model (reusing Home's verified c.ai and c.alert copy verbatim in both languages),
// followed by confirmed Lock, offline-queued SOS (retrying up to 24 hours), safer web and daily limits,
// Android + iPhone together, child visibility, and the store-edition phone comparison table.
const WORDS = {
  en: {
    title: "OSRA features",
    description: "What sets OSRA apart on Android and iPhone: OSRA's own safety AI in seven languages, confirmed device Lock, offline-queued SOS, both phones in one family, and an app your child can see.",
    hero: {
      h1: "Built for the moments that matter",
      lede: "A Lock that confirms it reached your child's phone, SOS that waits through lost signal, safety alerts in seven languages, both Android and iPhone in one family, and rules your child can see.",
      primary: "See downloads",
      secondary: "Read the guide",
    },
    pillars: {
      lock: {
        kicker: "Confirmed controls",
        title: "A Lock that tells you it arrived",
        text: "When you tap Lock from your phone, OSRA shows Pending and then Confirmed by device once your child's phone applies it. You do not have to guess whether a command went through.",
        detail: "Works on both Android and iPhone. You can also Pause internet on Android, Pause apps and sites on iPhone, grant Extra time on Android, or Ring the phone to find it (iOS 26 or later on iPhone).",
      },
      sos: {
        kicker: "Offline-ready emergency help",
        title: "SOS that waits until the phone is online again",
        detail: "Paired with Saved places (arrival and departure alerts for home, school, or other places) and Locate now. Location history is deleted after 30 days.",
      },
      phones: {
        kicker: "Android and iPhone together",
        title: "Both apps on both phone types",
        text: "OSRA Parent and OSRA Kids run on Android and on iPhone (and iPad for children). Mix phone types freely inside one family, and invite a co-parent or legal guardian with clear permissions.",
        detail: "Windows and Mac apps are coming soon in Q1 2027.",
      },
      visible: {
        kicker: "Open, never hidden",
        title: "Your child sees the same rules you do",
        text: "OSRA Kids never hides on your child's phone. They can open it at any time to see their rules, remaining time and what is shared with you — and tap Ask to open (or Request access on iPhone) when they need an app.",
        detail: "You receive their request on your phone and answer it in one tap.",
      },
    },
    limits: {
      h2: "Daily limits, app rules and safer browsing",
      lede: "Set a steady routine for school days and weekends, and adjust it whenever family life changes.",
      appsText: "On Android: allow, block, set daily per-app limits, keep school apps always open, and hear when a new app is installed. On iPhone: app blocking and up to 20 always-allowed apps through Apple's Screen Time, picked on the child's iPhone.",
      webText: "On Android: 13 recommended site categories blocked from the start once the web filter is set up, single-site allow and block lists, SafeSearch, and YouTube Restricted Mode. On iPhone: single-site filtering with up to 50 blocked and 50 allowed sites.",
    },
    compare: {
      h2: "What works on each phone",
      lede: "Each operating system allows different controls. Here is what works at launch on a child's Android phone and a child's iPhone.",
      cols: ["Feature", "Child's Android phone", "Child's iPhone or iPad"],
      rows: [
        ["Daily limits and schedules", "Daily and weekend limits, bedtime, school hours and routines", "Through Apple's Screen Time (daily limits need iOS 17.4 or later)"],
        ["App rules", "Allow, block, per-app limits, always allowed, new-app alerts", "App blocking and up to 20 always-allowed apps picked on the child's iPhone (no single-app limit)"],
        ["Web filter", "13 categories, single sites, SafeSearch, YouTube Restricted Mode", "Single sites (up to 50 blocked and 50 allowed)"],
        ["Controls from your phone", "Lock (Confirmed by device), Pause internet, Extra time, Ring", "Lock (Confirmed by device), Pause apps and sites, Ring (iOS 26 or later); Extra time not yet"],
        ["Location, places, SOS and requests", "Saved places, Locate now, offline-queued SOS (retries up to 24 hours), Ask to open", "Saved places, Locate now, offline-queued SOS (retries up to 24 hours), Request access"],
        ["Chat and search safety alerts", "Supported apps on screen, with consent. Not available in every country yet.", "Not available on a child's iPhone"],
        ["Child visibility and languages", "Always visible; seven languages (EN, AR, FR, TR, UR, ID, MS)", "Always visible; seven languages (EN, AR, FR, TR, UR, ID, MS)"],
      ],
    },
  },
  ar: {
    title: "مزايا تطبيق أسرة",
    description: "ما يميّز تطبيق أسرة على أندرويد وآيفون: قفل يؤكّده الجهاز، واستغاثة تُحفظ عند انقطاع الإنترنت، وتنبيهات سلامة بسبع لغات، وهواتف مختلفة في عائلة واحدة، وتطبيق يراه طفلك.",
    hero: {
      h1: "للحظات التي تهمّ عائلتك",
      lede: "قفل يؤكّد وصوله إلى هاتف طفلك، واستغاثة تنتظر عودة الاتصال، وتنبيهات سلامة بسبع لغات، وأندرويد وآيفون في عائلة واحدة، وقواعد يراها طفلك.",
      primary: "اطّلع على التنزيلات",
      secondary: "اقرأ الدليل",
    },
    pillars: {
      lock: {
        kicker: "أوامر مؤكّدة",
        title: "قفل يخبرك بأنه وصل",
        text: "عندما تضغط «قفل» على هاتفك، يعرض تطبيق أسرة «قيد الانتظار»، ثم «أكّده الجهاز» بعد تنفيذ القفل على هاتف طفلك. فلا تتساءل هل وصل الأمر أم لا.",
        detail: "يعمل على أندرويد وآيفون. ويمكنك أيضًا إيقاف الإنترنت مؤقتًا على أندرويد، وإيقاف التطبيقات والمواقع مؤقتًا على آيفون، ومنح وقت إضافي على أندرويد، وتشغيل رنين الهاتف للعثور عليه (على آيفون مع iOS 26 أو أحدث).",
      },
      sos: {
        kicker: "مساعدة عند الطوارئ، حتى بلا إنترنت",
        title: "استغاثة تنتظر حتى يعود الهاتف متصلًا",
        detail: "ومعها الأماكن المحفوظة، مع تنبيه عند الوصول إلى المنزل أو المدرسة أو مكان آخر وعند المغادرة، و«تحديد الموقع الآن». ويُحذف سجل المواقع الجغرافية بعد 30 يومًا.",
      },
      phones: {
        kicker: "أندرويد وآيفون معًا",
        title: "التطبيقان على نوعَي الهواتف",
        text: "يعمل تطبيق أسرة وتطبيق أسرة للأطفال على أندرويد وعلى آيفون، ويعمل تطبيق أسرة للأطفال على آيباد أيضًا. اجمع بين النوعين في عائلة واحدة كما تشاء، وادعُ الوالد الآخر أو وليّ أمر بصلاحيات واضحة.",
        detail: "ويندوز وماك قريبًا في الربع الأول من 2027.",
      },
      visible: {
        kicker: "ظاهر، لا يختبئ أبدًا",
        title: "يرى طفلك القواعد نفسها التي تراها",
        text: "لا يختبئ تطبيق أسرة للأطفال على هاتف طفلك أبدًا. يمكنه أن يفتحه في أي وقت ليرى قواعده والوقت المتبقي وما يُشارك معك. وعندما يحتاج إلى تطبيق محظور، يضغط زر طلب الفتح، أو «اطلب السماح» على آيفون.",
        detail: "يصلك طلبه على هاتفك، وتجيبه بضغطة واحدة.",
      },
    },
    limits: {
      h2: "الحدود اليومية وقواعد التطبيقات وإنترنت أكثر أمانًا",
      lede: "ضع روتينًا ثابتًا لأيام المدرسة وعطلة نهاية الأسبوع، وغيّره كلما تغيّرت ظروفكم.",
      appsText: "على أندرويد: اسمح بتطبيق أو احظره، أو ضع له حدًّا يوميًا، أو اترك تطبيقات المدرسة مفتوحة دائمًا، ويصلك تنبيه عند تثبيت تطبيق جديد. وعلى آيفون: حظر التطبيقات، وحتى 20 تطبيقًا مسموحًا دائمًا من خلال «مدة استخدام الجهاز» من آبل، وتختارها على آيفون طفلك.",
      webText: "على أندرويد: 13 فئة من المواقع نوصي بحظرها، وهي محظورة من البداية، وقوائم للمواقع المسموح بها والمحظورة، والبحث الآمن، و«وضع تقييد المحتوى» في يوتيوب. وعلى آيفون: تصفية مواقع بعينها، حتى 50 موقعًا محظورًا و50 موقعًا مسموحًا به.",
    },
    compare: {
      h2: "ما الذي يعمل على كل هاتف؟",
      lede: "يسمح كل نظام بأشياء مختلفة. إليك ما يعمل عند الإطلاق على هاتف أندرويد وعلى آيفون لدى طفلك.",
      cols: ["الميزة", "هاتف أندرويد لدى طفلك", "آيفون أو آيباد لدى طفلك"],
      rows: [
        ["الحدود اليومية والمواعيد", "حد يومي وحد لعطلة نهاية الأسبوع، ووقت النوم والساعات المدرسية والروتين", "من خلال «مدة استخدام الجهاز» من آبل (يتطلب الحد اليومي iOS 17.4 أو أحدث)"],
        ["قواعد التطبيقات", "السماح والحظر، وحد لكل تطبيق، وتطبيقات مسموحة دائمًا، وتنبيه عند تثبيت تطبيق جديد", "حظر التطبيقات، وحتى 20 تطبيقًا مسموحًا دائمًا تختارها على آيفون طفلك (دون حد لتطبيق واحد بعينه)"],
        ["تصفية المواقع", "13 فئة، ومواقع بعينها، والبحث الآمن، و«وضع تقييد المحتوى» في يوتيوب", "مواقع بعينها (حتى 50 محظورًا و50 مسموحًا به)"],
        ["الأوامر من هاتفك", "القفل (يؤكّده الجهاز)، وإيقاف الإنترنت مؤقتًا، والوقت الإضافي، والرنين", "القفل (يؤكّده الجهاز)، وإيقاف التطبيقات والمواقع مؤقتًا، والرنين (iOS 26 أو أحدث). الوقت الإضافي غير متاح بعد"],
        ["الموقع والأماكن والاستغاثة والطلبات", "الأماكن المحفوظة، و«تحديد الموقع الآن»، واستغاثة تُحفظ حتى 24 ساعة بلا إنترنت، وطلب فتح تطبيق", "الأماكن المحفوظة، و«تحديد الموقع الآن»، واستغاثة تُحفظ حتى 24 ساعة بلا إنترنت، و«اطلب السماح»"],
        ["تنبيهات السلامة في المحادثات وعمليات البحث", "في التطبيقات المدعومة وبعد موافقتك. غير متاحة في كل البلدان بعد", "غير متاحة على آيفون طفلك"],
        ["الظهور واللغات", "ظاهر دائمًا، وبسبع لغات (العربية والإنجليزية والفرنسية والتركية والأردية والإندونيسية والملايوية)", "ظاهر دائمًا، وبسبع لغات (العربية والإنجليزية والفرنسية والتركية والأردية والإندونيسية والملايوية)"],
      ],
    },
  },
};

export default function features(c, { esc, p, open2, pic2, plate, arrived, page }) {
  const f = WORDS[c.lang];
  const P = f.pillars;
  const cmp = f.compare;
  const list = (items, cls = "four") => `<ul class="${cls}">\n${items.map((x) => `<li><h3>${esc(x.title)}</h3><p>${esc(x.text)}</p></li>`).join("\n")}\n</ul>`;
  const openMore = `
<div class="actions"><a class="button" href="${p(c, "/download/")}">${esc(f.hero.primary)}</a><a class="button ghost" href="${p(c, "/guide/")}">${esc(f.hero.secondary)}</a></div>
<p class="fine">${esc(c.hero.fine)}</p>`;

  const body = `${open2(c, { h1: f.hero.h1, lede: f.hero.lede, more: openMore, scene: "wake" })}
<section class="band sand" id="early"><div class="wrap">
<h2>${esc(c.alert.h2)}</h2>
<div class="cols"><p class="lede">${esc(c.alert.lede)}</p>
<figure class="coach"><blockquote>${esc(c.alert.coach)}</blockquote><figcaption>${esc(c.alert.coachNote)}</figcaption></figure></div>
${list(c.alert.facts, "three")}
</div></section>

<section class="stop ai" id="ai"><div class="wrap"><div class="say">
<h2>${esc(c.ai.h2)}</h2>
<p class="lede">${esc(c.ai.lede)}</p>
</div></div>
${pic2(c, "ai")}
<div class="wrap below">
${list(c.ai.items, "four")}
<p class="fine">${esc(c.ai.fine)}</p>
</div></section>

<section class="band" id="lock"><div class="wrap side">
<div>
<p class="feat-kicker">${esc(P.lock.kicker)}</p>
<h2>${esc(P.lock.title)}</h2>
<p class="lede">${esc(P.lock.text)}</p>
<p class="feat-detail">${esc(P.lock.detail)}</p>
</div>
${plate(c, "switches-m", c.guide.alts.switches)}
</div></section>

${arrived(c)}

<section class="stop sos" id="sos"><div class="wrap"><div class="say">
<p class="feat-kicker">${esc(P.sos.kicker)}</p>
<h2>${esc(P.sos.title)}</h2>
<p>${esc(c.worries.rows[4].a)}</p>
<p class="feat-detail">${esc(P.sos.detail)}</p>
</div></div>
${pic2(c, "sos")}
</section>

<section class="band kids" id="limits"><div class="wrap side">
<div>
<h2>${esc(f.limits.h2)}</h2>
<p class="lede">${esc(f.limits.lede)}</p>
<ul class="say2">
<li><h3>${esc(c.control.rules.title)}</h3><p>${esc(f.limits.appsText)}</p></li>
<li><h3>${esc(c.control.web.title)}</h3><p>${esc(f.limits.webText)}</p></li>
</ul>
</div>
${plate(c, "rules-m", c.guide.alts.rules)}
</div></section>

<section class="band dusk" id="phones"><div class="wrap side flip">
<div>
<p class="feat-kicker">${esc(P.phones.kicker)}</p>
<h2>${esc(P.phones.title)}</h2>
<p class="lede">${esc(P.phones.text)}</p>
<p class="feat-detail">${esc(P.phones.detail)}</p>
</div>
${plate(c, "duo-m", `${c.hero.parentAlt} ${c.hero.kidsAlt}`)}
</div></section>

<section class="band sand" id="visible"><div class="wrap side">
<div>
<p class="feat-kicker">${esc(P.visible.kicker)}</p>
<h2>${esc(P.visible.title)}</h2>
<p class="lede">${esc(P.visible.text)}</p>
<p class="feat-detail">${esc(P.visible.detail)}</p>
</div>
${plate(c, "pair-m", c.guide.alts.pair)}
</div></section>

<section class="band" id="compare"><div class="wrap">
<h2>${esc(cmp.h2)}</h2>
<p class="lede">${esc(cmp.lede)}</p>
<table class="feat-cmp">
<thead><tr>${cmp.cols.map((x) => `<th scope="col">${esc(x)}</th>`).join("")}</tr></thead>
<tbody>
${cmp.rows.map(([a, b, d]) => `<tr><th scope="row">${esc(a)}</th><td data-on="${esc(cmp.cols[1])}">${esc(b)}</td><td data-on="${esc(cmp.cols[2])}">${esc(d)}</td></tr>`).join("\n")}
</tbody>
</table>
</div></section>

<section class="stop close" id="next"><div class="wrap"><div class="say">
<h2>${esc(c.foot.tagline)}</h2>
<p class="lede">${esc(c.hero.fine)}</p>
<div class="actions"><a class="button" href="${p(c, "/download/")}">${esc(f.hero.primary)}</a><a class="button ghost" href="${p(c, "/guide/")}">${esc(f.hero.secondary)}</a></div>
</div></div>
${pic2(c, "close")}
</section>
`;

  return page(c, {
    key: "features",
    path: p(c, "/features/"),
    alt: c.lang === "ar" ? "/features/" : "/ar/features/",
    title: f.title,
    description: f.description,
    body,
  });
}
