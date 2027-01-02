// "How it works": one day told from both phones. At every hour the amber ball (the child) crosses a track from her phone to the
// parent's ring. An SOS without internet waits at a gap; at bedtime nothing has to cross; a Lock runs the other way.
// The facts were checked against the apps by Ahmed (osra-security#292). Change a line here only together with the apps.
// way: "over" = her phone to yours, "wait" = the same with a gap, "rest" = nothing crosses, "back" = yours to hers.
const STOPS = [
  ["home", "rest", "dusk"], ["school", "over", ""], ["game", "over", "kids"], ["chat", "over", "sand"],
  ["sos", "wait", ""], ["night", "rest", "dark"], ["lock", "back", "deep2"],
];

const WORDS = {
  en: {
    title: "How OSRA works: one day on two phones",
    description: "What your child sees on their phone and what you see on yours, hour by hour: arriving at school, asking for an app, a worrying message, an SOS without internet, bedtime and Lock.",
    h1: "Two phones, one day",
    lede: "Maya is out in the world. Her phone has OSRA Kids, yours has OSRA. Here is what passes between them.",
    hers: "Her phone", yours: "Your phone",
    stops: {
      home: ["The evening before", "You start together", "You sit down side by side. OSRA Kids shows her what it checks and the family rules.", "You choose the rules and tap “Allow” for her phone."],
      school: ["07:50", "She gets to school", "She walks through the gate. There is nothing to tap.", "You get a place alert: she has reached school. You saved the place once."],
      game: ["15:10", "She finds a new game", "It is blocked. She taps “Ask to open”. On an iPhone the button says “Request access”.", "You see what she asked for and answer in one tap."],
      chat: ["16:20", "Someone writes something cruel", "The message is on her screen, in a chat app that OSRA supports.", "You get a safety alert with a short excerpt, and advice for the first words. OSRA can miss a message or get one wrong.", "On a child's Android phone. Not available in every country yet."],
      sos: ["17:40", "She needs help, and there is no internet", "She sends an SOS. OSRA Kids keeps it for up to 24 hours and tells her it is waiting.", "When her phone is back online, OSRA Kids tries again. You get the alert, with the place when it is available."],
      night: ["21:00", "Bedtime", "Her apps rest until morning. The ones you always allow stay open.", "Nothing to do. You set it once."],
      lock: ["Any time", "You tap Lock", "The lock screen covers her phone.", "First you read “Pending”, then “Confirmed by device”. You don't have to guess whether it arrived."],
    },
    table: {
      h2: "The same day on Android and on iPhone", lede: "What counts is the phone your child uses. Yours can be either.",
      cols: ["On your child's phone", "Android", "iPhone"],
      rows: [
        ["Block apps, daily limit, bedtime", "Yes", "Yes, through Apple's Screen Time. You pick the apps on the child's iPhone."],
        ["A limit for one single app", "Yes", "No"],
        ["Web filter", "Categories and single sites", "Single sites"],
        ["Checks of messages and searches", "Yes, in supported apps. Not available in every country yet.", "No"],
        ["Location, places, requests, SOS", "Yes", "Yes"],
        ["Extra time from your phone", "Yes", "Not yet"],
        ["Ring", "Yes", "With iOS 26 or later"],
      ],
    },
    end: { h2: "She knows it's there", lede: "She sees her rules, her time and what is shared with you. OSRA Kids never hides on her phone.", button: "Set it up, step by step" },
  },
  ar: {
    title: "كيف يعمل تطبيق أسرة: يوم واحد على هاتفين",
    description: "ما يراه طفلك على هاتفه وما تراه أنت على هاتفك، ساعة بساعة: الوصول إلى المدرسة، وطلب فتح تطبيق، ورسالة مقلقة، واستغاثة بلا إنترنت، ووقت النوم، والقفل.",
    h1: "هاتفان ويوم واحد",
    lede: "مايا خارج البيت. على هاتفها تطبيق أسرة للأطفال، وعلى هاتفك تطبيق أسرة. وهذا ما ينتقل بينهما.",
    hers: "على هاتفها", yours: "على هاتفك",
    stops: {
      home: ["في مساء اليوم السابق", "تبدآن معًا", "تجلسان جنبًا إلى جنب. يعرض عليها تطبيق أسرة للأطفال قواعد العائلة وما يفحصه التطبيق.", "تختار القواعد، ثم تضغط «السماح» للموافقة على هاتفها."],
      school: ["07:50", "مايا تصل إلى المدرسة", "تدخل من البوابة، ولا تحتاج إلى أن تضغط شيئًا.", "يصلك تنبيه بأنها وصلت إلى المدرسة. يكفي أن تحفظ المكان مرة واحدة."],
      game: ["15:10", "مايا تجد لعبة جديدة", "اللعبة محظورة، فتضغط زر طلب الفتح. وعلى آيفون اسم الزر «اطلب السماح».", "ترى ما طلبته وتجيبها بضغطة واحدة."],
      chat: ["16:20", "أحدهم يكتب لمايا كلامًا جارحًا", "تظهر الرسالة على شاشتها في تطبيق محادثة مدعوم.", "يصلك تنبيه سلامة فيه مقتطف قصير، ومعه نصيحة تساعدك على بدء الحديث. وقد لا يلتقط الفحص بعض الرسائل، وقد يخطئ أحيانًا.", "يعمل هذا الفحص على هواتف أندرويد فقط، وهو غير متاح في كل البلدان بعد."],
      sos: ["17:40", "مايا تحتاج إلى المساعدة، ولا يوجد إنترنت", "ترسل استغاثة. يحفظها تطبيق أسرة للأطفال مدة تصل إلى 24 ساعة، ويخبرها بأنها قيد الانتظار.", "عندما يعود هاتفها متصلًا بالإنترنت، يعاود تطبيق أسرة للأطفال إرسالها. ويصلك التنبيه مع موقع الهاتف إذا كان متاحًا."],
      night: ["21:00", "وقت النوم", "تتوقف تطبيقاتها حتى الصباح. أما التطبيقات التي تسمح بها دائمًا، فتبقى مفتوحة.", "لا يلزمك شيء. ضبطت الوقت مرة واحدة."],
      lock: ["في أي وقت", "أنت تضغط «قفل»", "تظهر شاشة القفل على هاتفها.", "تقرأ أولًا «قيد الانتظار»، ثم «أكّده الجهاز». فلا تتساءل هل وصل الأمر أم لا."],
    },
    table: {
      h2: "اليوم نفسه على أندرويد وعلى آيفون", lede: "المهم هو الهاتف الذي يستخدمه طفلك. أما هاتفك أنت، فيمكن أن يكون أيًّا منهما.",
      cols: ["على هاتف طفلك", "أندرويد", "آيفون"],
      rows: [
        ["حظر التطبيقات والحد اليومي ووقت النوم", "نعم", "نعم، من خلال «مدة استخدام الجهاز» من آبل. تختار التطبيقات على آيفون طفلك."],
        ["حدّ لتطبيق واحد بعينه", "نعم", "لا"],
        ["تصفية المواقع", "فئات ومواقع بعينها", "مواقع بعينها"],
        ["فحص الرسائل وعمليات البحث", "نعم، في التطبيقات المدعومة. وهو غير متاح في كل البلدان بعد.", "لا"],
        ["الموقع والأماكن والطلبات والاستغاثة", "نعم", "نعم"],
        ["وقت إضافي من هاتفك", "نعم", "ليس بعد"],
        ["الرنين", "نعم", "نعم، مع iOS 26 أو أحدث"],
      ],
    },
    end: { h2: "مايا تعرف أنه موجود", lede: "ترى قواعدها ووقتها وما يُشارك معك. ولا يختبئ تطبيق أسرة للأطفال على هاتفها أبدًا.", button: "الإعداد خطوة بخطوة" },
  },
};

// The parent: the ring of the mark without the ball, which is on its way.
const RING = '<svg viewBox="16 16 68 68" aria-hidden="true"><path d="M76 50 A26 26 0 1 1 50 24" fill="none" stroke="currentColor" stroke-width="12" stroke-linecap="round"/><path class="lit" d="M73.5 53 A24 24 0 1 1 50 21.5" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round"/></svg>';

export default function how(c, { esc, p, open2, pic2, page }) {
  const w = WORDS[c.lang], t = w.table;
  const stop = ([key, way, ground]) => {
    const [time, title, hers, yours, only] = w.stops[key];
    return `<section class="band ${ground}" id="${key}"><div class="wrap">
<h2><time>${esc(time)}</time> ${esc(title)}</h2>
<div class="cross ${way}"><span class="rail" aria-hidden="true"><i></i>${RING}</span>
<div><h3>${esc(w.hers)}</h3><p>${esc(hers)}</p></div>
<div><h3>${esc(w.yours)}</h3><p>${esc(yours)}</p></div>
</div>${only ? `\n<p class="only">${esc(only)}</p>` : ""}
</div></section>`;
  };
  const body = `${open2(c, { h1: w.h1, lede: w.lede, scene: "route" })}
${STOPS.map(stop).join("\n")}
<section class="band" id="phones"><div class="wrap">
<h2>${esc(t.h2)}</h2><p class="lede">${esc(t.lede)}</p>
<table class="both"><thead><tr>${t.cols.map((x) => `<th scope="col">${esc(x)}</th>`).join("")}</tr></thead>
<tbody>
${t.rows.map(([a, b, d]) => `<tr><th scope="row">${esc(a)}</th><td data-on="${esc(t.cols[1])}">${esc(b)}</td><td data-on="${esc(t.cols[2])}">${esc(d)}</td></tr>`).join("\n")}
</tbody></table>
</div></section>

<section class="stop close" id="next"><div class="wrap"><div class="say">
<h2>${esc(w.end.h2)}</h2>
<p class="lede">${esc(w.end.lede)}</p>
<div class="actions"><a class="button" href="${p(c, "/guide/")}">${esc(w.end.button)}</a><a class="button ghost" href="${c.beta}">${esc(c.nav.join)}</a></div>
</div></div>
${pic2(c, "close")}
</section>
`;
  return page(c, { key: "how", path: p(c, "/how/"), alt: c.lang === "ar" ? "/how/" : "/ar/how/", title: w.title, description: w.description, body });
}
