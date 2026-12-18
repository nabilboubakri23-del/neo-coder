# NEO-CODER

وكيل برمجة كتسيّرو من التيليفون. Codex (الوكيل الرسمي ديال OpenAI، مفتوح المصدر) خدام فـ Render المجاني،
و كتوصل ليه من المتصفح، و كيخدم بـ API مجاني (Groq).

## شنو كاين فيه

- **Codex CLI** — الوكيل. 130 ميغا RAM، خفيف على 512 ميغا ديال Render.
- **ttyd** — طرفية فالمتصفح، محمية بـ user/password.
- **Groq** — موديل `openai/gpt-oss-120b` مجاني (Responses API).
- **GitHub** — الكود كيتخزن فـ repo، و كيترجع يتنزّل مع كل restart.
- **MongoDB Atlas** (اختياري) — snapshot ديال الworkspace و ديال حالة الوكيل.

## النشر (دقيقة وحدة)

1. دوس على رابط النشر ديال Render (Blueprint) و ختار `Apply`.
2. عمر المتغيرات:
   - `GROQ_API_KEY` — من console.groq.com (مجاني، بلا كارط)
   - `TTYD_PASSWORD` — كلمة السر ديالك
   - `GITHUB_REPO` — بحال `nabilboubakri23-del/NEO-BOT` (اختياري)
   - `GITHUB_TOKEN` — token fine-grained، صلاحية Contents: read/write على داك الrepo (اختياري)
   - `MONGODB_URI` — connection string ديال Atlas المجاني (اختياري)
3. ملي يسالي، حل `https://<service>.onrender.com`، دخّل `coder` + كلمة السر، و كتب `codex`.

## المتغيرات

| المتغير | الافتراضي | شنو كيدير |
|---|---|---|
| `MODEL` | `openai/gpt-oss-120b` | الموديل |
| `MODEL_SMALL` | `openai/gpt-oss-20b` | موديل احتياطي: `codex -p small` ملي يطيح الrate limit |
| `PROVIDER` | `groq` | `groq` ولا `custom` |
| `CUSTOM_BASE_URL` / `CUSTOM_API_KEY` | — | أي API متوافق مع OpenAI (مع `PROVIDER=custom`) |
| `AUTOSAVE_INTERVAL` | `300` | كل شحال من ثانية كيدير push |
| `SELFTEST` | `1` | اختبار Codex فالخلفية من بعد ما تحل الطرفية |
| `KEEPALIVE` | `auto` | `auto` / `always` / `off` |
| `TTYD_USER` | `coder` | يوزر الطرفية |
| `TTYD_PASSWORD` | — | كلمة السر (إلزامية، بلاها الخدمة ما كتبداش) |
| `GITHUB_REPO` | — | repo اللي كيخدم عليه |
| `GITHUB_TOKEN` | — | توكن ديال الpush |
| `MONGODB_URI` | — | تخزين الحالة |

## شنو ما كيخدمش فالمجاني

- **ال512 ميغا RAM**: الوكيل خدام، و لكن build كبير (npm install + tests) يمكن يقتلو.
- **الديسك كيمسح** مع كل restart ولا spin-down. الكود صافي كيتحفظ فـ GitHub، و الحالة فـ Mongo.
- **السبات**: Render كينعس من بعد 15 دقيقة بلا حركة. `KEEPALIVE=auto` كيبقيه فيق غير وقتاش كتخدم بيه.
- **750 ساعة فالشهر** لكل workspace: خدمة واحدة دايمة كتاخد تقريبا كاملة. بجوج خدمات دايمة كيتسدّو بجوج.
- **حدود الAPI المجاني**: Groq عندو rate limit، و الوكيل كيحرق tokens بسرعة.

## كيفاش كيتحفظ الخدمة

- **GitHub** هو الديسك: autosave كل 5 دقايق (مستقل على KEEPALIVE)، و push أخير ملي Render كيطفي الخدمة (SIGTERM).
- **Mongo** كيحفظ حالة Codex ديما، و الworkspace غير إلا ما كانش GitHub.
- التوكن ما كيتكتبش فـ `.git/config`، كيتقرا من المتغير وقت الpush.

## English summary

Codex CLI + ttyd on Render's free tier, pointed at Groq's free `openai/gpt-oss-120b` via the
Responses API. Workspace lives in a GitHub repo (cloned on boot, autosaved every 5 min);
optional MongoDB Atlas snapshot for state. Free tier caveats: 512 MB RAM, no persistent disk,
15-minute idle sleep, 750 instance hours per workspace per month.
