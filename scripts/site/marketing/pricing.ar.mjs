// Arabic words of the Pricing page (/ar/pricing/): same structure as pricing.en.mjs.
// All price figures live in PRICES below so Monday's store-step check changes one place only (Western digits R9).
// Reuses verbatim Arabic from copy.ar.mjs (093f1a65a), app_ar.arb, and PR #2498; lines marked PENDING ARABIC BUREAU REVIEW
// will be replaced verbatim with the Arabic Bureau's reply before publication.
export const PRICES = {
  offerUntil: "30 أبريل 2027",
  family: {
    children: 3,
    devices: 5,
    monthlyLaunch: "0.99 دولار",
    monthlyFull: "1.49 دولار",
    yearlyLaunch: "10.49 دولار",
    yearlyFull: "15.99 دولار",
  },
  plus: {
    children: 10,
    devices: 40,
    monthlyLaunch: "1.69 دولار",
    monthlyFull: "2.49 دولار",
    yearlyLaunch: "17.49 دولار",
    yearlyFull: "26.49 دولار",
  },
};

export default {
  title: "باقات تطبيق أسرة وأسعارها", // verbatim copy.ar.mjs
  description:
    "ابدأ بـ 14 يومًا مجانًا في كل بلد — من دون طريقة دفع ولن يُخصم أي مبلغ تلقائيًا. باقتان عائليتان بسيطتان مع مزايا الحماية نفسها في كلتيهما.", // PENDING ARABIC BUREAU REVIEW

  hero: {
    h1: "باقتان. ومزايا الحماية كلها في كلتيهما.", // PENDING ARABIC BUREAU REVIEW
    lede: "ابدأ بـ 14 يومًا مجانًا في كل بلد — من دون طريقة دفع ولن يُخصم أي مبلغ تلقائيًا. يختلف بين الباقتين عدد الأطفال وأجهزة الأطفال فقط.", // PENDING ARABIC BUREAU REVIEW
    status: "الشراء من داخل التطبيق فقط · قريبًا على جوجل بلاي وآب ستور", // PENDING ARABIC BUREAU REVIEW
    colLaunch: "سعر الإطلاق", // PENDING ARABIC BUREAU REVIEW
    colFull: "السعر الأساسي", // PENDING ARABIC BUREAU REVIEW
    tiers: [
      {
        plate: "plan1-m",
        alt: "بيت واحد وأمامه ثلاث كرات.", // verbatim copy.ar.mjs
        name: "العائلة", // verbatim copy.ar.mjs
        children: `حتى ${PRICES.family.children} أطفال`, // PENDING ARABIC BUREAU REVIEW
        devices: `حتى ${PRICES.family.devices} من أجهزة الأطفال`, // PENDING ARABIC BUREAU REVIEW
        rows: [
          {
            kind: "شهري", // verbatim app_ar.arb
            launchPrice: PRICES.family.monthlyLaunch,
            launchSub: "شهريًا لأول 3 أشهر", // PENDING ARABIC BUREAU REVIEW
            fullPrice: PRICES.family.monthlyFull,
            fullSub: "شهريًا بعد ذلك", // PENDING ARABIC BUREAU REVIEW
          },
          {
            kind: "سنوي", // verbatim app_ar.arb
            launchPrice: PRICES.family.yearlyLaunch,
            launchSub: "للسنة الأولى", // PENDING ARABIC BUREAU REVIEW
            fullPrice: PRICES.family.yearlyFull,
            fullSub: "سنويًا بعد ذلك", // PENDING ARABIC BUREAU REVIEW
          },
        ],
        note: "تناسب معظم العائلات على أندرويد وآيفون وآيباد، إضافة إلى ويندوز وماك عند توفّرهما في الربع الأول من 2027.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        plate: "plan2-m",
        alt: "بيتان متجاوران وأمامهما عشر كرات.", // verbatim copy.ar.mjs
        name: "العائلة بلس", // verbatim copy.ar.mjs
        children: `حتى ${PRICES.plus.children} أطفال`, // PENDING ARABIC BUREAU REVIEW
        devices: `حتى ${PRICES.plus.devices} من أجهزة الأطفال`, // PENDING ARABIC BUREAU REVIEW
        rows: [
          {
            kind: "شهري", // verbatim app_ar.arb
            launchPrice: PRICES.plus.monthlyLaunch,
            launchSub: "شهريًا لأول 3 أشهر", // PENDING ARABIC BUREAU REVIEW
            fullPrice: PRICES.plus.monthlyFull,
            fullSub: "شهريًا بعد ذلك", // PENDING ARABIC BUREAU REVIEW
          },
          {
            kind: "سنوي", // verbatim app_ar.arb
            launchPrice: PRICES.plus.yearlyLaunch,
            launchSub: "للسنة الأولى", // PENDING ARABIC BUREAU REVIEW
            fullPrice: PRICES.plus.yearlyFull,
            fullSub: "سنويًا بعد ذلك", // PENDING ARABIC BUREAU REVIEW
          },
        ],
        note: "للعائلات الأكبر أو البيوت التي تضم هواتف وأجهزة لوحية وأجهزة كمبيوتر لكل طفل.", // PENDING ARABIC BUREAU REVIEW
        featured: true,
      },
    ],
    offerTitle: `أسعار الإطلاق حتى ${PRICES.offerUntil}`, // PENDING ARABIC BUREAU REVIEW
    offerText: `العائلات التي تشترك حتى ${PRICES.offerUntil} تدفع سعر الإطلاق لأول 3 أشهر (في الاشتراك الشهري) أو للسنة الأولى (في الاشتراك السنوي)، ثم يتجدد الاشتراك بالسعر الأساسي المعروض بجانبه ما لم يُلغَ. يُستفاد من سعر الإطلاق مرة واحدة. وهواتف الوالدين لا تُحتسب ضمن حد الأجهزة.`, // PENDING ARABIC BUREAU REVIEW
    changeDown:
      "يمكنك الانتقال إلى باقة العائلة عندما يصبح عدد أطفالك وأجهزتهم ضمن حدودها.", // PENDING ARABIC BUREAU REVIEW
    taxNote:
      "الأسعار المعروضة بالدولار الأمريكي. يتم الشراء من داخل تطبيق أسرة للوالدين عبر جوجل بلاي أو آب ستور فقط، وليس من هذا الموقع. ويعرض لك المتجر السعر النهائي بعملتك المحلية مع أي ضريبة قبل أن تدفع.", // PENDING ARABIC BUREAU REVIEW
  },

  trial: {
    h2: "ابدأ بـ 14 يومًا مجانًا", // PENDING ARABIC BUREAU REVIEW
    lede: "تبدأ الأيام المجانية عندما تؤكد بريدك الإلكتروني. لا تحتاج إلى طريقة دفع، ولن يُخصم أي مبلغ تلقائيًا.", // verbatim #2498
    bar: {
      free: "14 يومًا مجانًا", // verbatim #2498
      check: "اليوم 14: بلا خصم", // PENDING ARABIC BUREAU REVIEW
      after: "اشترك أو تتوقف مؤقتًا", // PENDING ARABIC BUREAU REVIEW
    },
    steps: [
      {
        label: "اليوم 1", // PENDING ARABIC BUREAU REVIEW
        title: "أكّد بريدك الإلكتروني", // PENDING ARABIC BUREAU REVIEW
        text: "تبدأ الأيام الـ 14 المجانية فور تأكيد بريدك الإلكتروني. أقرن هواتف أطفالك وجرّبوا القواعد معًا.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        label: "من اليوم 1 إلى 14", // PENDING ARABIC BUREAU REVIEW
        title: "جرّب تطبيق أسرة بلا بطاقة دفع", // PENDING ARABIC BUREAU REVIEW
        text: "يعرض التطبيق كل يوم عدد الأيام المجانية المتبقية. يمكنك الاشتراك في أي وقت، أو الانتظار حتى تنتهي الأيام الـ 14.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        label: "بعد اليوم 14", // PENDING ARABIC BUREAU REVIEW
        title: "لن يُخصم أي مبلغ تلقائيًا", // verbatim #2498
        text: "من دون اشتراك، تتوقف جميع ميزات الحماية في تطبيق أسرة مؤقتًا، بما فيها الاستغاثة والرنين. إذا كان الهاتف مقفلًا من خلال التطبيق، يُرفع القفل. وتظل المكالمات العادية ومكالمات الطوارئ متاحة. وتبقى عائلتك وأجهزتك المقترنة وقواعدك.", // PENDING ARABIC BUREAU REVIEW
      },
    ],
    usNote: "الولايات المتحدة: الأطفال دون سن 13 عامًا غير مشمولين في الأيام الـ 14 المجانية.", // PENDING ARABIC BUREAU REVIEW
  },

  included: {
    h2: "الفرق بين الباقتين في الحجم فقط", // verbatim copy.ar.mjs
    lede: "تشمل الباقتان الحماية نفسها تمامًا — لا توجد ميزة محجوزة لباقة أعلى.", // PENDING ARABIC BUREAU REVIEW
    items: [
      {
        title: "أجهزة أطفالك كلها معًا", // PENDING ARABIC BUREAU REVIEW
        text: "تشمل هواتف أندرويد وآيفون وأجهزة آيباد ضمن حد باقتك، إضافة إلى أجهزة ويندوز وماك عند توفّرهما في الربع الأول من 2027.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        title: "الوالدان معًا بلا تكلفة إضافية", // PENDING ARABIC BUREAU REVIEW
        text: "ادعُ والدًا مشاركًا أو وليّ أمر آخر من دون أي تكلفة إضافية. هواتف الوالدين لا تُحتسب ضمن حد الأجهزة. مدير العائلة فقط يمكنه الاشتراك أو تغيير الباقة.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        title: "وقت الشاشة وقواعد التطبيقات وأمان الإنترنت", // PENDING ARABIC BUREAU REVIEW
        text: "الحد اليومي ووقت النوم والساعات المدرسية والروتين وحظر التطبيقات وتصفية المواقع، بالقدر الذي يسمح به كل نظام تشغيل.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        title: "الموقع الجغرافي والأماكن المحفوظة والاستغاثة", // PENDING ARABIC BUREAU REVIEW
        text: "الأماكن المحفوظة، ومعرفة الموقع الآن، وزر الاستغاثة. لا يوجد إنترنت؟ يحفظ تطبيق أسرة للأطفال نداء الاستغاثة ويعاود الإرسال عندما يعود الهاتف متصلًا، لمدة تصل إلى 24 ساعة.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        title: "تنبيهات سلامة المحادثات حيث تتوفر", // PENDING ARABIC BUREAU REVIEW
        text: "في تطبيقات أندرويد المدعومة وبموافقتك. لا تتوفر على آيفون طفلك. غير متاحة في كل البلدان بعد.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        title: "بلا إعلانات ولا بيع للبيانات", // verbatim copy.ar.mjs
        text: "اشتراكك هو ما يموّل تطبيق أسرة. لا يعرض تطبيق أسرة إعلانات، ولا نبيع بيانات عائلتك.", // verbatim copy.ar.mjs
      },
    ],
  },

  billing: {
    h2: "قواعد واضحة للفوترة والإلغاء", // PENDING ARABIC BUREAU REVIEW
    lede: "بلا حيل لإبقائك مشتركًا، وبلا رسوم مفاجئة.", // PENDING ARABIC BUREAU REVIEW
    rows: [
      {
        q: "طريقة الإلغاء", // PENDING ARABIC BUREAU REVIEW
        a: "يمكنك الإلغاء في أي وقت من جوجل بلاي (على أندرويد) أو من اشتراكات حساب آبل (على آيفون). يوقف الإلغاء التجديد القادم، وتبقى عائلتك محمية حتى نهاية الفترة التي دفعت مقابلها.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        q: "حذف حسابك لا يلغي الاشتراك", // verbatim app_ar.arb
        a: "يتولى جوجل بلاي أو آب ستور إدارة اشتراكك، لذلك فإن حذف حسابك في تطبيق أسرة لا يوقف التجديد. ألغِ اشتراكك أولًا من المتجر حتى لا يستمر خصم المبالغ منك.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        q: "لا توجد باقة مجانية بعد الأيام الـ 14", // PENDING ARABIC BUREAU REVIEW
        a: "من دون اشتراك، تتوقف جميع ميزات الحماية في تطبيق أسرة مؤقتًا، بما فيها الاستغاثة والرنين. إذا كان الهاتف مقفلًا من خلال التطبيق، يُرفع القفل. وتظل المكالمات العادية ومكالمات الطوارئ متاحة. وتبقى عائلتك وأجهزتك المقترنة وقواعدك لتستأنف الحماية إذا اشتركت لاحقًا.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        q: "أندرويد وآيفون في العائلة نفسها", // PENDING ARABIC BUREAU REVIEW
        a: "اشتراك واحد يغطي النظامين معًا. اشترك مرة واحدة من أي الهاتفين — فالباقة المشتراة من جوجل بلاي تعمل على تطبيق الوالدين في آيفون أيضًا، والعكس صحيح. وتديرها من المتجر الذي اشتريتها منه.", // PENDING ARABIC BUREAU REVIEW
      },
    ],
  },

  faq: {
    h2: "أسئلة حول الأسعار", // PENDING ARABIC BUREAU REVIEW
    termsPrefix: "تجد شروط الفوترة الكاملة في ", // PENDING ARABIC BUREAU REVIEW
    termsLink: "القسم 7 من شروط الاستخدام (بالإنجليزية)", // PENDING ARABIC BUREAU REVIEW
    items: [
      {
        q: "هل أحتاج إلى طريقة دفع خلال الأيام الـ 14 المجانية؟", // PENDING ARABIC BUREAU REVIEW
        a: "لا. تبدأ الأيام المجانية عندما تؤكد بريدك الإلكتروني. لا تُدخل بطاقة أو طريقة دفع، ولن يُخصم أي مبلغ تلقائيًا عند انتهائها.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        q: "ماذا يحدث إذا اشتركت قبل انتهاء الأيام الـ 14 المجانية؟", // PENDING ARABIC BUREAU REVIEW
        a: "يبدأ اشتراكك المدفوع في ذلك اليوم وتنتهي الأيام المجانية المتبقية. ويعرض لك التطبيق ذلك بوضوح قبل التأكيد.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        q: "ما الفرق بين باقة العائلة وباقة العائلة بلس؟", // PENDING ARABIC BUREAU REVIEW
        a: `تشمل الباقتان مزايا الحماية نفسها. تغطي باقة العائلة حتى ${PRICES.family.children} أطفال و${PRICES.family.devices} من أجهزة الأطفال (${PRICES.family.monthlyLaunch} شهريًا لأول 3 أشهر ثم ${PRICES.family.monthlyFull}؛ أو ${PRICES.family.yearlyLaunch} للسنة الأولى ثم ${PRICES.family.yearlyFull}). وتغطي باقة العائلة بلس حتى ${PRICES.plus.children} أطفال و${PRICES.plus.devices} من أجهزة الأطفال (${PRICES.plus.monthlyLaunch} شهريًا لأول 3 أشهر ثم ${PRICES.plus.monthlyFull}؛ أو ${PRICES.plus.yearlyLaunch} للسنة الأولى ثم ${PRICES.plus.yearlyFull}). تُطبَّق أسعار الإطلاق مرة واحدة للعائلات التي تشترك حتى ${PRICES.offerUntil}.`, // PENDING ARABIC BUREAU REVIEW
      },
      {
        q: "هل توجد باقة مجانية بعد الأيام الـ 14 المجانية؟", // PENDING ARABIC BUREAU REVIEW
        a: "لا. من دون اشتراك، تتوقف جميع ميزات الحماية في تطبيق أسرة مؤقتًا، بما فيها الاستغاثة والرنين. إذا كان الهاتف مقفلًا من خلال التطبيق، يُرفع القفل. وتظل المكالمات العادية ومكالمات الطوارئ متاحة. وتبقى عائلتك وأجهزتك المقترنة وقواعدك.", // PENDING ARABIC BUREAU REVIEW
      },
      {
        q: "كيف تعمل طلبات الاسترداد؟", // PENDING ARABIC BUREAU REVIEW
        a: "يعالج جوجل بلاي أو آب ستور عملية الدفع، لذلك تخضع طلبات الاسترداد لقواعد المتجر وقوانين حماية المستهلك المعمول بها. راجع القسم 7 من شروط الاستخدام للتفاصيل الكاملة.", // PENDING ARABIC BUREAU REVIEW
      },
    ],
  },

  closing: {
    primary: "كل التنزيلات", // verbatim copy.ar.mjs
    secondary: "انضم إلى النسخة التجريبية", // verbatim copy.ar.mjs
  },
};
