# Support: "I can't get into my account" and "delete my account"

For everybody who answers support@osratech.com. Decided in #2379 and ADR-0031.

## The rule

1. **Support never resets two-step verification, never changes an email address or a password, and never deletes an account
   or a family.** Not after a passport picture, not after a call, not for somebody who knows every detail of the family.
   The person who is best at pretending to be a parent is somebody close to the family.
2. **Send the text below, unchanged,** in the language of the email. If it's none of the seven, send
   the English one. It names the ways that exist.
3. **Don't say whether an account exists** for an address, who is in a family, or how an account is protected.
4. **Never ask for** a password, a code or an identity document. If somebody sends one, delete that email and say so.
5. **"Our family is being deleted, and I don't think the owner asked for it."** OSRA tells a parent to write to us when
   only the owner can cancel (#2400, ADR-0052). Support can stop that deletion and nothing else. Forward the email to
   the technical lead on the same day. Whoever has access to the server runs `node dist/scripts/family-wait-stop.js` with
   the SHA-256 of the sender's email address and their own name (`printf '%s' "$ADDRESS" | tr A-Z a-z | sha256sum`), so that the address is
   in no log. Stopping is always safe: nothing is deleted, every parent gets an email, and the owner can ask again. Stop it
   also when you're not sure. Answer only: "We looked at it. Every parent of a family gets an email when a deletion stops."
6. **None of the ways works for them?** Answer with the same text and write a line in the team's list: the date and which
   way failed. No name, no address.

## The text

### English

**Subject:** Your OSRA account

> Hello,
>
> For your family's safety, we don't open, change or delete accounts by hand. These are the ways that work:
>
> **I forgot my password.** Open OSRA and tap "Forgot password?" on the sign-in screen.
>
> **I lost my authenticator, but I have a recovery code.** Tap "Lost your authenticator?" on the sign-in screen and enter the code.
>
> **I have no recovery code left.** On the same page, tap "No recovery code left? Request a reset". You need your password, access to your email, and one of these: a code on your child's phone, or another parent of your family who approves it. Then you wait 72 hours.
>
> **I want to delete my account.** In the OSRA app, open Settings and tap Delete account, under Account. Without the app, use https://osratech.com/delete-account/
>
> Please don't send us passwords, codes or identity documents.
>
> The OSRA team

### العربية

**الموضوع:** حسابك في تطبيق أسرة

> مرحبًا،
>
> حفاظًا على سلامة عائلتك، لا نفتح الحسابات ولا نغيّرها ولا نحذفها يدويًا. هذه هي الطرق المتاحة:
>
> **نسيت كلمة المرور.** افتح تطبيق أسرة واضغط «هل نسيت كلمة المرور؟» في شاشة تسجيل الدخول.
>
> **فقدت تطبيق المصادقة ولديّ رمز استرداد.** اضغط «هل فقدت تطبيق المصادقة؟» في شاشة تسجيل الدخول وأدخل الرمز.
>
> **لم يبقَ لديّ أي رمز استرداد.** في الصفحة نفسها، اضغط «لم يتبقَّ لديك رمز استرداد؟ اطلب إعادة تعيين». ستحتاج إلى كلمة المرور، وإلى الوصول إلى بريدك الإلكتروني، وإلى أحد الأمرين: رمز على هاتف طفلك، أو موافقة مدير آخر للعائلة أو والد مشارك. بعد ذلك تنتظر 72 ساعة.
>
> **أريد حذف حسابي.** في تطبيق أسرة، افتح «الإعدادات»، ثم اضغط على «حذف الحساب» ضمن قسم «الحساب». ومن دون التطبيق، استخدم https://osratech.com/ar/delete-account/
>
> من فضلك لا ترسل إلينا كلمات مرور أو رموزًا أو وثائق هوية.
>
> فريق تطبيق أسرة

### Français

**Objet :** Votre compte OSRA

> Bonjour,
>
> Pour la sécurité de votre famille, nous n’ouvrons, ne modifions et ne supprimons aucun compte manuellement. Voici les solutions possibles :
>
> **J’ai oublié mon mot de passe.** Ouvrez OSRA et touchez « Mot de passe oublié ? » sur l’écran de connexion.
>
> **J’ai perdu mon authentificateur, mais j’ai un code de récupération.** Touchez « Vous avez perdu votre authentificateur ? » sur l’écran de connexion et saisissez le code.
>
> **Je n’ai plus de code de récupération.** Sur la même page, touchez « Plus aucun code de récupération ? Demander une réinitialisation ». Il vous faut votre mot de passe, l’accès à votre e-mail et l’un des éléments suivants : un code affiché sur le téléphone de votre enfant, ou l’approbation d’un autre parent de votre famille. Vous attendez ensuite 72 heures.
>
> **Je veux supprimer mon compte.** Dans l’application OSRA, ouvrez Paramètres et touchez « Supprimer le compte », sous Compte. Sans l’application, utilisez https://osratech.com/delete-account/
>
> Merci de ne pas nous envoyer de mots de passe, de codes ni de pièces d’identité.
>
> L’équipe OSRA

### Türkçe

**Konu:** OSRA hesabınız

> Merhaba,
>
> Ailenizin güvenliği için hesapları elle açmıyor, değiştirmiyor veya silmiyoruz. Kullanabileceğiniz yollar şunlardır:
>
> **Şifremi unuttum.** OSRA’yı açın ve giriş ekranında "Şifrenizi mi unuttunuz?" seçeneğine dokunun.
>
> **Kimlik doğrulama uygulamamı kaybettim ama bir kurtarma kodum var.** Giriş ekranında "Kimlik doğrulama uygulamanızı mı kaybettiniz?" seçeneğine dokunun ve kodu girin.
>
> **Hiç kurtarma kodum kalmadı.** Aynı sayfada "Kurtarma kodunuz kalmadı mı? Sıfırlama isteyin" seçeneğine dokunun. Şifreniz, e-postanıza erişim ve şunlardan biri gerekir: çocuğunuzun telefonundaki bir kod veya ailenizdeki başka bir ebeveynin onayı. Ardından 72 saat beklersiniz.
>
> **Hesabımı silmek istiyorum.** OSRA uygulamasında Ayarlar’ı açın ve Hesap altında "Hesabı sil" seçeneğine dokunun. Uygulama yoksa şu sayfayı kullanın: https://osratech.com/delete-account/
>
> Lütfen bize şifre, kod veya kimlik belgesi göndermeyin.
>
> OSRA ekibi

### اردو

**موضوع:** آپ کا OSRA اکاؤنٹ

> السلام علیکم،
>
> آپ کے خاندان کی حفاظت کے لیے ہم ہاتھ سے کوئی اکاؤنٹ نہیں کھولتے، نہ تبدیل کرتے ہیں اور نہ حذف کرتے ہیں۔ یہ طریقے دستیاب ہیں:
>
> **میں پاس ورڈ بھول گیا/گئی۔** OSRA کھولیں اور سائن ان اسکرین پر "پاس ورڈ بھول گئے؟" پر ٹیپ کریں۔
>
> **میرا توثیق کار کھو گیا ہے، لیکن میرے پاس بازیافتی کوڈ ہے۔** سائن ان اسکرین پر "کیا توثیق کار کھو گیا؟" پر ٹیپ کریں اور کوڈ درج کریں۔
>
> **میرے پاس کوئی بازیافتی کوڈ باقی نہیں۔** اسی صفحے پر "کوئی بازیافتی کوڈ باقی نہیں؟ ری سیٹ کی درخواست کریں" پر ٹیپ کریں۔ آپ کو اپنے پاس ورڈ، اپنے ای میل تک رسائی، اور ان میں سے ایک کی ضرورت ہوگی: آپ کے بچے کے فون پر کوڈ، یا آپ کے خاندان کے دوسرے والدین کی منظوری۔ اس کے بعد 72 گھنٹے انتظار کرنا ہوگا۔
>
> **میں اپنا اکاؤنٹ حذف کرنا چاہتا/چاہتی ہوں۔** OSRA ایپ میں ترتیبات کھولیں اور اکاؤنٹ کے تحت "اکاؤنٹ حذف کریں" پر ٹیپ کریں۔ ایپ کے بغیر یہ صفحہ استعمال کریں: https://osratech.com/delete-account/
>
> براہ کرم ہمیں پاس ورڈ، کوڈ یا شناختی دستاویزات نہ بھیجیں۔
>
> OSRA ٹیم

### Bahasa Indonesia

**Subjek:** Akun OSRA Anda

> Halo,
>
> Demi keamanan keluarga Anda, kami tidak membuka, mengubah, atau menghapus akun secara manual. Berikut cara yang tersedia:
>
> **Saya lupa kata sandi.** Buka OSRA dan ketuk "Lupa kata sandi?" di layar masuk.
>
> **Saya kehilangan autentikator, tetapi punya kode pemulihan.** Ketuk "Kehilangan autentikator Anda?" di layar masuk dan masukkan kodenya.
>
> **Saya tidak punya kode pemulihan lagi.** Di halaman yang sama, ketuk "Tidak punya kode pemulihan lagi? Minta pengaturan ulang". Anda memerlukan kata sandi, akses ke email Anda, dan salah satu dari berikut: kode di ponsel anak Anda, atau persetujuan orang tua lain di keluarga Anda. Setelah itu Anda menunggu 72 jam.
>
> **Saya ingin menghapus akun saya.** Di aplikasi OSRA, buka Pengaturan dan ketuk "Hapus akun", di bawah Akun. Tanpa aplikasi, gunakan https://osratech.com/delete-account/
>
> Mohon jangan mengirimkan kata sandi, kode, atau dokumen identitas kepada kami.
>
> Tim OSRA

### Bahasa Melayu

**Subjek:** Akaun OSRA anda

> Helo,
>
> Demi keselamatan keluarga anda, kami tidak membuka, menukar atau memadam akaun secara manual. Berikut ialah cara yang tersedia:
>
> **Saya terlupa kata laluan.** Buka OSRA dan ketik "Terlupa kata laluan?" pada skrin log masuk.
>
> **Saya kehilangan apl pengesah, tetapi ada kod pemulihan.** Ketik "Hilang pengesah anda?" pada skrin log masuk dan masukkan kod itu.
>
> **Saya tiada kod pemulihan lagi.** Pada halaman yang sama, ketik "Tiada kod pemulihan lagi? Minta penetapan semula". Anda memerlukan kata laluan, akses kepada e-mel anda, dan salah satu daripada berikut: kod pada telefon anak anda, atau kelulusan ibu bapa lain dalam keluarga anda. Selepas itu anda menunggu 72 jam.
>
> **Saya mahu memadam akaun saya.** Dalam apl OSRA, buka Tetapan dan ketik "Padam akaun", di bawah Akaun. Tanpa apl, gunakan https://osratech.com/delete-account/
>
> Sila jangan hantar kata laluan, kod atau dokumen pengenalan diri kepada kami.
>
> Pasukan OSRA
