# NEO-CODER

وكيل برمجة كتسيّرو من التيليفون. Codex (الوكيل الرسمي ديال OpenAI، مفتوح المصدر) خدام فـ Render المجاني،
و كتوصل ليه من المتصفح، و كيخدم بـ API مجاني (Groq).

## شنو كاين فيه

- **Codex CLI** — الوكيل. 130 ميغا RAM، خفيف على 512 ميغا ديال Render.
- **ttyd** — طرفية فالمتصفح، محمية بـ user/password.
- **FreeLLMAPI** — كيجمع بزاف ديال APIs مجانيين (Groq, Gemini, OpenRouter, Cerebras, Mistral, NVIDIA…) فـ endpoint واحد داخل الcontainer. ملي واحد يوصل للحد ولا يطيح، كيدوز أوتوماتيكيا للي موراه. Codex كيخدم بـ `model = auto`.
- **Groq مباشر** — آخر احتياط إلا FreeLLMAPI ما طلعش (محدود: Responses beta ديال Groq كيرفض شي حقول اللي Codex كيصيفط).
- `codex -p big` = gpt-oss-120b، `codex -p small` = gpt-oss-20b (عبر FreeLLMAPI).
- **GitHub** — الكود كيتخزن فـ repo، و كيترجع يتنزّل مع كل restart.
- **MongoDB Atlas** (اختياري) — snapshot ديال الworkspace و ديال حالة الوكيل.

## النشر (دقيقة وحدة)

1. دوس على رابط النشر ديال Render (Blueprint) و ختار `Apply`.
2. عمر المتغيرات:
   - `GROQ_API_KEY` — من console.groq.com (مجاني، بلا كارط)
   - كل ما زدتي مفاتيح مجانية، كل ما الوكيل ما كيتوقفش: `GEMINI_API_KEY` (aistudio.google.com)، `OPENROUTER_API_KEY`، `CEREBRAS_API_KEY`، `MISTRAL_API_KEY`، `NVIDIA_API_KEY`، `SAMBANOVA_API_KEY`، `HF_TOKEN`، `COHERE_API_KEY`، `ZHIPU_API_KEY`
   - بلا حتى مفتاح، كاين Kilo و OVH مجانيين بلا key كآخر احتياط (Kilo كيسجل الprompts ديال الموديلات المجانية؛ `FREELLMAPI_KEYLESS=0` باش تحيدهم)
   - `TTYD_PASSWORD` — كلمة السر ديالك
   - `GITHUB_REPO` — بحال `nabilboubakri23-del/NEO-BOT` (اختياري)
   - `GITHUB_TOKEN` — token fine-grained، صلاحية Contents: read/write على داك الrepo (اختياري)
   - `MONGODB_URI` — connection string ديال Atlas المجاني (اختياري)
3. ملي يسالي، حل `https://<service>.onrender.com`، دخّل `coder` + كلمة السر، و كتب `codex`.

## المتغيرات

| المتغير | الافتراضي | شنو كيدير |
|---|---|---|
| `MODEL` | `openai/gpt-oss-120b` | الموديل |
| `MODEL_SMALL` | `openai/gpt-oss-20b` | الموديل ديال `codex -p small` |
| `PROVIDER` | `auto` | `auto` (FreeLLMAPI، و Groq إلا طاح) / `freellmapi` / `groq` / `custom` |
| `FREELLMAPI` | `1` | `0` = بلا FreeLLMAPI |
| `FREELLMAPI_MODEL` | `auto` | موديل معين بدل الاختيار الأوتوماتيكي |
| `FREELLMAPI_STRATEGY` | `balanced` | `balanced` / `reliable` / `smartest` / `fastest` / `priority` |
| `FREELLMAPI_ENCRYPTION_KEY` | (Render كيولدو) | تشفير المفاتيح؛ ما تبدلوش |
| `FREELLMAPI_CONFIG_EXTRA` | — | JSON إضافي للconfig ديال FreeLLMAPI |
| `CUSTOM_BASE_URL` / `CUSTOM_API_KEY` | — | أي API فيه `/v1/responses` (`codex -p custom`) |
| `AUTOSAVE_INTERVAL` | `300` | كل شحال من ثانية كيدير push |
| `SELFTEST` | `1` | اختبار Codex فالخلفية من بعد ما تحل الطرفية |
| `KEEPALIVE` | `auto` | `auto` / `always` / `off` |
| `TTYD_USER` | `coder` | يوزر الطرفية |
| `TTYD_PASSWORD` | — | كلمة السر (إلزامية، 12 حرف على الأقل، بلاها الخدمة ما كتبداش) |
| `TTYD_MAX_CLIENTS` | `2` | أقصى عدد جلسات طرفية متزامنة (1-10) |
| `AUTOSAVE_MAX_FILE_MB` | `10` | الملفات الأكبر من هاد الحجم ما كيتدفعوش في autosave |
| `GITHUB_REPO` | — | repo اللي كيخدم عليه |
| `GITHUB_TOKEN` | — | توكن ديال الpush |
| `MONGODB_URI` | — | تخزين الحالة |

## شنو ما كيخدمش فالمجاني

- **ال512 ميغا RAM**: الوكيل خدام، و لكن build كبير (npm install + tests) يمكن يقتلو.
- **الديسك كيمسح** مع كل restart ولا spin-down. الكود صافي كيتحفظ فـ GitHub، و الحالة فـ Mongo.
- **السبات**: Render كينعس من بعد 15 دقيقة بلا حركة. `KEEPALIVE=auto` كيبقيه فيق غير وقتاش كتخدم بيه.
- **750 ساعة فالشهر** لكل workspace: خدمة واحدة دايمة كتاخد تقريبا كاملة. بجوج خدمات دايمة كيتسدّو بجوج.
- **حدود الAPI المجاني**: كل مزود عندو rate limit؛ FreeLLMAPI كيدور بيناتهم، و لكن الجودة كتبدل حسب الموديل اللي طاح عليه.
- **RAM**: FreeLLMAPI (~150-200 ميغا) + Codex (~130 ميغا) فـ 512. إلا تقتل، `FREELLMAPI_HEAP_MB=160`.

## كيفاش كيتحفظ الخدمة

- **GitHub** هو الديسك: autosave كل 5 دقايق (مستقل على KEEPALIVE)، و push أخير ملي Render كيطفي الخدمة (SIGTERM).
- **Mongo** كيحفظ حالة Codex ديما، و الworkspace غير إلا ما كانش GitHub. كيبقاو آخر 3 نسخ، والاسترجاع كيرفض الأرشيفات الخربة ولا اللي فيها مسارات خطيرة.
- التوكن ما كيتكتبش فـ `.git/config`، كيتقرا من المتغير وقت الpush.
- **حماية autosave**: ما كيدفعش `.env` (من غير `.env.example`)، ولا `node_modules`، ولا مفاتيح `*.pem`/`*.key`، ولا ملفات أكبر من `AUTOSAVE_MAX_FILE_MB`، وكيوقف إلا بان شي سر في التغييرات ولا كان merge/conflict ما سالاش.
- **الأمان**: الطرفية عندها وصول كامل، فكلمة السر خاصها تكون طويلة وعشوائية (12+). إلا كانت عندك كلمة سر قصيرة من قبل، بدّلها قبل النشر، ولا حط `TTYD_ALLOW_WEAK_PASSWORD=1` مؤقتا غير باش ما توقفش الخدمة.

## English summary

Codex CLI + ttyd on Render's free tier, pointed at Groq's free `openai/gpt-oss-120b` via the
Responses API. Workspace lives in a GitHub repo (cloned on boot, autosaved every 5 min);
optional MongoDB Atlas snapshot for state. Free tier caveats: 512 MB RAM, no persistent disk,
15-minute idle sleep, 750 instance hours per workspace per month.
