// The setup steps and the six problems, for a child's Android phone and for a child's iPhone, as [whose phone, English, Arabic].
// "p" = the parent's phone, "k" = the child's. The words are those of the help videos (osra-security#292): checked against the
// apps by Ahmed, the Arabic signed by the Arabic Language Bureau. Change a line here only together with the apps.
const account = [
  ["p", "Install OSRA on your phone.", "ثبّت تطبيق أسرة على هاتفك."],
  ["p", "Open it, tap “Create account” and create your family account. The password needs at least 12 characters.", "افتحه واضغط «إنشاء حساب»، ثم أنشئ حساب العائلة. يجب ألا تقل كلمة المرور عن 12 حرفًا."],
  ["p", "Open our email and confirm your address. No email? Look in the spam folder or tap “Send a new link”.", "افتح رسالتنا وأكّد بريدك الإلكتروني. لم تصلك الرسالة؟ ابحث في مجلد الرسائل غير المرغوب فيها أو اضغط «إرسال رابط جديد»."],
  ["p", "Add your child: name and date of birth. Confirm that you are the parent or guardian. In the United States, children under 13 are not included in the 14 free days.", "أضف طفلك: الاسم وتاريخ الميلاد. أكّد أنك وليّ أمر هذا الطفل. في الولايات المتحدة، الأطفال دون سن 13 عامًا غير مشمولين في الأيام الـ14 المجانية."],
  ["p", "Set the daily routine: screen time, bedtime, school hours. You can change it at any time, or tap “Skip for now”.", "حدّد الروتين اليومي: وقت الشاشة ووقت النوم والساعات المدرسية. يمكنك تغييره في أي وقت، أو الضغط على «التخطي حاليًا»."],
];
const pin = ["k", "Set a parent PIN: 4 to 8 digits. Do not share it with your child.", "عيّن رمز PIN للوالدين من 4 إلى 8 أرقام. لا تشاركه مع طفلك."];
const allow = ["p", "Tap “Allow” if it is the phone in front of you.", "اضغط «السماح» إذا كان هو الهاتف الذي أمامك."];

export const SETUP = {
  android: [
    { key: "first", steps: account },
    {
      key: "switches", steps: [
        ["k", "Install OSRA Kids on your child's phone, open it and tap “Start”. It asks for the permissions one by one.", "ثبّت تطبيق أسرة للأطفال على هاتف طفلك، وافتحه واضغط «البدء». سيطلب منك الأذونات واحدًا بعد الآخر."],
        ["k", "Accessibility: turn on OSRA Kids. For app blocking, limits and message checks.", "افتح «تسهيل الاستخدام» وفعّل تطبيق أسرة للأطفال. بهذا يعمل حظر التطبيقات والحدود وفحص الرسائل. قد تجد هذه الصفحة في هاتفك باسم «إمكانية الوصول»."],
        ["k", "Usage access: turn on OSRA Kids. It counts screen time.", "الوصول إلى بيانات الاستخدام: فعّل تطبيق أسرة للأطفال. بهذا يُحسب وقت الشاشة."],
        ["k", "Display over other apps: turn it on. It shows the lock and pause screens.", "العرض فوق التطبيقات الأخرى: فعّله. بهذا تظهر شاشتا القفل والإيقاف المؤقت."],
        ["k", "Battery: choose “Unrestricted”. Some phones call it “No restrictions”. Your changes then arrive on time.", "البطارية: اختر «غير مقيد»، ويُسمى في بعض الهواتف «بدون قيود». بهذا تصل تغييراتك في وقتها."],
        ["k", "Device admin: tap “Activate”. OSRA Kids then can't be removed without the parent PIN.", "مسؤول الجهاز: اضغط «تفعيل». بهذا لا يمكن إزالة تطبيق أسرة للأطفال دون رمز PIN للوالدين."],
        ["k", "Web filter: tap “OK”. It blocks unsafe sites.", "تصفية المواقع: اضغط «حسنًا». بهذا تُحظر المواقع غير الآمنة."],
        ["k", "Location: tap “While using the app”, then choose “Allow all the time”. You then see where the phone is.", "الموقع: اضغط «أثناء استخدام التطبيق»، ثم اختر «السماح طوال الوقت». بهذا ترى مكان الهاتف."],
        ["k", "Notifications: tap “Allow”.", "الإشعارات: اضغط «سماح»."],
      ],
      note: ["See a countdown? Wait until it ends, then tap. Some phones count down about 10 seconds first.", "ظهر عدّ تنازلي؟ انتظر حتى ينتهي، ثم اضغط. في بعض الهواتف يظهر عدّ تنازلي لنحو 10 ثوانٍ."],
    },
    {
      key: "pair", steps: [
        ["p", "Your phone shows a QR code.", "يظهر رمز QR على هاتفك."],
        ["k", "Tap “Scan QR code”. Allow the camera. It only reads the code.", "اضغط «مسح رمز QR». اسمح باستخدام الكاميرا. وهي لقراءة الرمز فقط."],
        ["k", "Compare the code, then tap “Confirm and pair”.", "قارن الرمز، ثم اضغط «تأكيد وإقران»."],
        allow,
      ],
    },
    {
      key: "rules", steps: [
        pin,
        ["k", "Read the family rules together.", "اقرآ قواعد العائلة معًا."],
        ["p", "Choose the apps to check. Message checks work on Android. They can miss things or be wrong.", "اختر التطبيقات التي تريد فحصها. يعمل فحص الرسائل على أندرويد، وقد يفوته شيء أو يخطئ."],
      ],
    },
  ],
  iphone: [
    { key: "first", steps: account },
    {
      key: "pair", steps: [
        ["k", "Install OSRA Kids on your child's iPhone. It needs a child's Apple Account in Family Sharing.", "ثبّت تطبيق أسرة للأطفال على هاتف آيفون لدى طفلك. يلزم حساب Apple لطفل ضمن «المشاركة العائلية»."],
        ["p", "Your phone shows a 6-digit code.", "يظهر رمز من 6 أرقام على هاتفك."],
        ["k", "Type the code, then tap “Connect”.", "اكتب الرمز، ثم اضغط «ربط»."],
        allow,
        pin,
      ],
    },
    {
      key: "switches", steps: [
        ["k", "Tap “Turn on Screen Time” and allow it. App limits and blocks need it.", "اضغط «تشغيل مدة استخدام الجهاز» ثم اسمح بذلك. هذه الخطوة لازمة لحدود التطبيقات وحظرها."],
        ["k", "Location: tap “Allow While Using App”. Then tap “Change to Always Allow”.", "الموقع: اضغط «السماح أثناء استخدام التطبيق». ثم اضغط «التغيير إلى السماح دائمًا»."],
        ["k", "Ringing: tap “Allow”. Only on iOS 26 or later.", "الرنين: اضغط «السماح». يتطلب ذلك iOS 26 أو أحدث."],
        ["k", "All three are on. Tap “Done”.", "الثلاثة مفعّلة. اضغط «تم»."],
      ],
    },
    {
      key: "rules", steps: [
        ["p", "Your phone asks about social apps. Tap “Continue”. Message checks work on Android phones only.", "يسألك هاتفك عن تطبيقات التواصل. اضغط «متابعة». فحص الرسائل متاح على هواتف أندرويد فقط."],
      ],
    },
  ],
};

// [the problem, what to do] in both languages.
export const PROBLEMS = {
  android: [
    [["The code expired or is already in use", "On your phone, tap “New code”, then scan or enter it."], ["انتهت صلاحية الرمز أو استُخدم على هاتف آخر", "على هاتفك، اضغط «رمز جديد» ثم امسحه أو أدخله."]],
    [["“Your parent declined this phone”", "Someone tapped “Deny” on the parent's phone. Make a new code, scan it, then tap “Allow”."], ["ظهرت رسالة برفض هذا الهاتف", "تم الضغط على «رفض» في هاتف وليّ الأمر. أنشئ رمزًا جديدًا وامسحه، ثم اضغط «السماح»."]],
    [["A command stays “Pending”", "Check that the child's phone is online. Then open its battery settings and allow OSRA Kids in the background. On a Xiaomi phone, turn on “Autostart” too."], ["بقي الأمر «قيد الانتظار»", "تأكّد من أن هاتف طفلك متصل بالإنترنت. ثم افتح إعدادات البطارية واسمح لتطبيق أسرة للأطفال بالعمل في الخلفية. وعلى هاتف شاومي، فعّل «التشغيل التلقائي» أيضًا."]],
    [["Sites aren't blocked", "On the child's phone, set “Private DNS” to “Automatic” and tap “Save”. Then check that the web filter is on."], ["مواقع الويب لا تُحظر", "على هاتف الطفل، اضبط «DNS الخاص» على «تلقائي»، ثم اضغط «حفظ». بعد ذلك تأكّد من أن تصفية المواقع مفعّلة."]],
    [["The location is old", "In the location settings of OSRA Kids, choose “Allow all the time”."], ["موقع طفلك قديم", "في إعدادات الموقع لتطبيق أسرة للأطفال، اختر «السماح طوال الوقت»."]],
    [["Consent is missing", "On your phone, open your child, then “Parental consent”, and tap “Grant consent”."], ["الموافقة ناقصة", "على هاتفك، افتح صفحة طفلك، ثم «موافقة الوالدين»، واضغط «منح الموافقة»."]],
  ],
  iphone: [
    [["The code expired or is already in use", "On your phone, tap “New code”, then type it on the iPhone."], ["انتهت صلاحية الرمز أو استُخدم على هاتف آخر", "على هاتفك، اضغط «رمز جديد»، ثم اكتبه على هاتف آيفون."]],
    [["“Your parent declined this phone”", "Someone tapped “Deny” on the parent's phone. Make a new code, type it on the iPhone, then tap “Allow”."], ["ظهرت رسالة برفض هذا الهاتف", "تم الضغط على «رفض» في هاتف وليّ الأمر. أنشئ رمزًا جديدًا، واكتبه على هاتف آيفون، ثم اضغط «السماح»."]],
    [["A command stays “Pending”", "Check that the child's phone is online. Then open OSRA Kids once on the iPhone."], ["بقي الأمر «قيد الانتظار»", "تأكّد من أن هاتف طفلك متصل بالإنترنت. ثم افتح تطبيق أسرة للأطفال مرة واحدة على هاتف آيفون."]],
    [["Screen Time can't be turned on", "The iPhone needs a child's Apple Account. Add your child to Family Sharing, then try again."], ["تعذّر تشغيل «مدة استخدام الجهاز»", "يحتاج الجهاز إلى حساب Apple لطفل. أضف طفلك إلى «المشاركة العائلية»، ثم حاول مرة أخرى."]],
    [["The location is old", "In OSRA Kids, tap “Open Settings”, then “Location”, and choose “Always”."], ["موقع طفلك قديم", "في تطبيق أسرة للأطفال، اضغط «فتح الإعدادات»، ثم «الموقع»، واختر «دائمًا»."]],
    [["Consent is missing", "On your phone, open your child, tap “Parental consent”, then “Grant consent”."], ["الموافقة ناقصة", "على هاتفك، افتح صفحة طفلك، واضغط «موافقة الوالدين»، ثم «منح الموافقة»."]],
  ],
};
