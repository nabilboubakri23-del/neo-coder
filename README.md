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
| `PROVIDER` | `groq` | `groq` ولا `freellmapi` |
| `KEEPALIVE` | `auto` | `auto` / `always` / `off` |
| `TTYD_USER` | `coder` | يوزر الطرفية |
| `TTYD_PASSWORD` | — | كلمة السر (إلزامية) |
| `GITHUB_REPO` | — | repo اللي كيخدم عليه |
| `GITHUB_TOKEN` | — | توكن ديال الpush |
| `MONGODB_URI` | — | تخزين الحالة |

## شنو ما كيخدمش فالمجاني

- **ال512 ميغا RAM**: الوكيل خدام، و لكن build كبير (npm install + tests) يمكن يقتلو.
- **الديسك كيمسح** مع كل restart ولا spin-down. الكود صافي كيتحفظ فـ GitHub، و الحالة فـ Mongo.
- **السبات**: Render كينعس من بعد 15 دقيقة بلا حركة. `KEEPALIVE=auto` كيبقيه فيق غير وقتاش كتخدم بيه.
- **750 ساعة فالشهر** لكل workspace: خدمة واحدة دايمة كتاخد تقريبا كاملة. بجوج خدمات دايمة كيتسدّو بجوج.
- **حدود الAPI المجاني**: Groq عندو rate limit، و الوكيل كيحرق tokens بسرعة.

## English summary

Codex CLI + ttyd on Render's free tier, pointed at Groq's free `openai/gpt-oss-120b` via the
Responses API. Workspace lives in a GitHub repo (cloned on boot, autosaved every 5 min);
optional MongoDB Atlas snapshot for state. Free tier caveats: 512 MB RAM, no persistent disk,
15-minute idle sleep, 750 instance hours per workspace per month.
