import type { Language, RatingKey } from "@/lib/types";

export interface FeedbackStrings {
  dir: "ltr" | "rtl";
  title: string;
  intro: string;
  ratingsLegend: string;
  ratingScale: string;
  ratings: Record<RatingKey, { label: string; hint: string }>;
  low: string;
  high: string;
  againLegend: string;
  yes: string;
  no: string;
  alias: string;
  aliasHint: string;
  comments: string;
  commentsHint: string;
  consentTitle: string;
  consentBody: string;
  consentLabel: string;
  consentRequired: string;
  ratingsRequired: string;
  againRequired: string;
  submit: string;
  sending: string;
  thanksTitle: string;
  thanksBody: string;
  another: string;
  languageLabel: string;
  helper: string;
  charsLeft: (n: number) => string;
}

export const FEEDBACK_STRINGS: Record<Language, FeedbackStrings> = {
  en: {
    dir: "ltr",
    title: "Tell us how Blinder worked for you",
    intro:
      "Thank you for trying Blinder. This short form takes about two minutes. Every question can be answered with the keyboard or a screen reader.",
    ratingsLegend: "How was it?",
    ratingScale: "1 = poor, 5 = excellent",
    ratings: {
      usefulness: { label: "Useful", hint: "Did the answers help you understand what was around you?" },
      speed: { label: "Fast enough", hint: "Did the answer come quickly after you asked?" },
      clarity: { label: "Clear", hint: "Were the spoken answers easy to understand?" },
      trust: { label: "Honest", hint: "Did Blinder say “I’m not sure” when it really did not know?" },
    },
    low: "poor",
    high: "excellent",
    againLegend: "Would you use Blinder again?",
    yes: "Yes",
    no: "No",
    alias: "Participant code (optional)",
    aliasHint: "The code the team gave you, for example P07. Please do not write your name.",
    comments: "Anything else? (optional)",
    commentsHint: "What worked, what did not, what you would change.",
    consentTitle: "Your agreement",
    consentBody:
      "Your answers are stored without your name and are used only for the Blinder course report. You can stop at any time, and you can ask the team to delete your answers.",
    consentLabel: "I agree to take part and for my answers to be used in the report.",
    consentRequired: "Please tick the agreement box first. Without it we cannot store your answers.",
    ratingsRequired: "Please answer all four rating questions.",
    againRequired: "Please say whether you would use Blinder again.",
    submit: "Send my answers",
    sending: "Sending…",
    thanksTitle: "Thank you",
    thanksBody: "Your answers were saved. You can close this page.",
    another: "Fill in another form",
    languageLabel: "Language",
    helper: "Blinder is a helper, not a replacement for a white cane or guide dog.",
    charsLeft: (n) => `${n} characters left`,
  },
  fr: {
    dir: "ltr",
    title: "Dites-nous comment Blinder a fonctionné pour vous",
    intro:
      "Merci d’avoir essayé Blinder. Ce court formulaire prend environ deux minutes. Toutes les questions se remplissent au clavier ou avec un lecteur d’écran.",
    ratingsLegend: "Comment était-ce ?",
    ratingScale: "1 = mauvais, 5 = excellent",
    ratings: {
      usefulness: {
        label: "Utile",
        hint: "Les réponses vous ont-elles aidé à comprendre ce qui vous entourait ?",
      },
      speed: { label: "Assez rapide", hint: "La réponse est-elle arrivée vite après votre question ?" },
      clarity: { label: "Clair", hint: "Les réponses parlées étaient-elles faciles à comprendre ?" },
      trust: {
        label: "Honnête",
        hint: "Blinder a-t-il dit « Je ne suis pas certain » quand il ne savait pas ?",
      },
    },
    low: "mauvais",
    high: "excellent",
    againLegend: "Utiliseriez-vous Blinder à nouveau ?",
    yes: "Oui",
    no: "Non",
    alias: "Code participant (facultatif)",
    aliasHint: "Le code donné par l’équipe, par exemple P07. N’écrivez pas votre nom.",
    comments: "Autre chose ? (facultatif)",
    commentsHint: "Ce qui a marché, ce qui n’a pas marché, ce que vous changeriez.",
    consentTitle: "Votre accord",
    consentBody:
      "Vos réponses sont enregistrées sans votre nom et servent uniquement au rapport du cours Blinder. Vous pouvez arrêter à tout moment et demander à l’équipe de supprimer vos réponses.",
    consentLabel: "J’accepte de participer et que mes réponses soient utilisées dans le rapport.",
    consentRequired:
      "Cochez d’abord la case d’accord. Sans elle, nous ne pouvons pas enregistrer vos réponses.",
    ratingsRequired: "Répondez aux quatre questions de notation.",
    againRequired: "Indiquez si vous utiliseriez Blinder à nouveau.",
    submit: "Envoyer mes réponses",
    sending: "Envoi…",
    thanksTitle: "Merci",
    thanksBody: "Vos réponses ont été enregistrées. Vous pouvez fermer cette page.",
    another: "Remplir un autre formulaire",
    languageLabel: "Langue",
    helper: "Blinder est une aide, pas un remplaçant de la canne blanche ou du chien guide.",
    charsLeft: (n) => `${n} caractères restants`,
  },
  ar: {
    dir: "rtl",
    title: "أخبرنا كيف كانت تجربتك مع بليندر",
    intro:
      "شكرًا لتجربتك بليندر. يستغرق هذا النموذج القصير دقيقتين تقريبًا. يمكن الإجابة عن كل الأسئلة بلوحة المفاتيح أو بقارئ الشاشة.",
    ratingsLegend: "كيف كانت التجربة؟",
    ratingScale: "1 = ضعيف، 5 = ممتاز",
    ratings: {
      usefulness: { label: "مفيد", hint: "هل ساعدتك الإجابات على فهم ما حولك؟" },
      speed: { label: "سريع بما يكفي", hint: "هل وصلت الإجابة بسرعة بعد سؤالك؟" },
      clarity: { label: "واضح", hint: "هل كانت الإجابات المنطوقة سهلة الفهم؟" },
      trust: { label: "صادق", hint: "هل قال بليندر «لست متأكدًا» عندما لم يكن يعرف فعلًا؟" },
    },
    low: "ضعيف",
    high: "ممتاز",
    againLegend: "هل ستستخدم بليندر مرة أخرى؟",
    yes: "نعم",
    no: "لا",
    alias: "رمز المشارك (اختياري)",
    aliasHint: "الرمز الذي أعطاك إياه الفريق، مثل P07. من فضلك لا تكتب اسمك.",
    comments: "هل لديك ما تضيفه؟ (اختياري)",
    commentsHint: "ما الذي نجح، وما الذي لم ينجح، وما الذي تودّ تغييره.",
    consentTitle: "موافقتك",
    consentBody:
      "تُحفظ إجاباتك من دون اسمك وتُستخدم فقط في تقرير مقرر بليندر. يمكنك التوقف في أي وقت، ويمكنك أن تطلب من الفريق حذف إجاباتك.",
    consentLabel: "أوافق على المشاركة وعلى استخدام إجاباتي في التقرير.",
    consentRequired: "يُرجى تحديد مربع الموافقة أولًا. لا يمكننا حفظ إجاباتك من دونه.",
    ratingsRequired: "يُرجى الإجابة عن أسئلة التقييم الأربعة.",
    againRequired: "يُرجى تحديد ما إذا كنت ستستخدم بليندر مرة أخرى.",
    submit: "أرسل إجاباتي",
    sending: "جارٍ الإرسال…",
    thanksTitle: "شكرًا لك",
    thanksBody: "تم حفظ إجاباتك. يمكنك إغلاق هذه الصفحة.",
    another: "املأ نموذجًا آخر",
    languageLabel: "اللغة",
    helper: "بليندر أداة مساعدة، وليس بديلًا عن العصا البيضاء أو الكلب المرشد.",
    charsLeft: (n) => `تبقّى ${n} حرفًا`,
  },
};
