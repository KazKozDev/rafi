# Аудит кода `walidboulanouar/rafi` и план доработки под сверхбыстрый мультимодальный Rafi (OpenAI-compatible + DeepSeek V4.1 Flash)

Дата аудита: 21 декабря 2026  
Репозиторий: `rafi/` (commit `67d3757`, v0.3.0+)

---

## 1. Главный вывод аудита: `rafi` оказался намного сильнее, чем кажется снаружи

В отличие от примитивных клонов, в `rafi` **уже реализовано ~80% сложной системной инженерии**:

1. **Нативный macOS Swift-клиент (`app/`) + Rust-клиенты для Windows/Linux (`clients/`):**
   - Меню-бар, плавающая командная строка, прозрачный оверлей для рисования поверх окон (`circle`, `arrow`, `step`, `label`, `answer`), системные разрешения, аппаратный перехват мыши и двойного `Esc`.
2. **Непрерывный буфер кадров (`src/rafi/capture/ring.py`):**
   - Потокобезопасный `FrameRing` (4 FPS по умолчанию, детектор изменений, ожидание кадра строго после клиентской метки времени `captured`).
3. **Уже есть `LiveAgent` с настоящим full-duplex (`src/rafi/live/agent.py`):**
   - Три параллельных `asyncio`-цикла: `_audio()` (непрерывный PCM), `_frames()` (change-gated видеопоток с адаптивным `frame_gap` и `burst_fps` после действий), `_events()` (параллельные `tool_call` в `asyncio.Task`, `barge_in`, голосовое `"stop"`, `task(delegate)`).
   - Готовые Live-бэкенды: `GeminiInteractionsBackend` (`gemini-live-duplex-1`), `GeminiLiveBackend` (`gemini-4-live`), `OpenAIRealtimeBackend` (`gpt-realtime-2.1`), `QwenOmniBackend`.
4. **Уже есть потоковый построчный планировщик и `DeepSeekProvider`:**
   - `src/rafi/brain/loop.py` парсит и отправляет команды **построчно во время SSE-стрима**, не дожидаясь конца генерации.
   - `src/rafi/providers/deepseek.py` уже настроен на `deepseek:deepseek-flash`: использует сетку `NORM1000` и отключает размышления (`thinking: {"type": "disabled"}`) ради минимального TTFT.
   - `src/rafi/providers/openai_compatible.py` работает с любым `/v1/chat/completions` сервером.
5. **Скоростные оптимизации «из коробки» (`BENCHMARKS.md`):**
   - `EarlyTranscriber` (`src/rafi/audio/early.py`) запускает STT в микропаузе *до* отпускания клавиши.
   - Локальные шорткаты (`instant.py`: скролл, поиск, назад/вперёд) срабатывают за **4–6 мс** без LLM.
   - `Resolver` (`src/rafi/live/resolve.py`) сначала ищет элементы через `AXUIElement` (несколько миллисекунд), и только потом через Vision-граундер.
   - Уже встроен `DexterPointer` (`src/rafi/point/dexter.py`) для 0.8B VLA `Dexter-1`.

---

## 2. Найденные узкие места и разрывы (что мешает «вау-скорости» с DeepSeek V4.1 Flash)

### Разрыв 1 (Критический): Нет OpenAI-совместимого `LiveBackend`
- `LiveAgent` (где видео + голос + действия работают одновременно) сейчас поддерживает только проприетарные Live/Realtime WebSocket API (`gemini-live`, `gemini-duplex`, `openai-realtime`, `qwen`).
- При выборе **DeepSeek V4.1 Flash** (или любого другого OpenAI-совместимого провайдера: DeepInfra, Fireworks, Baseten, OpenRouter, vLLM) пользователь выпадает из `LiveAgent` в обычный пошаговый `Brain` (`Push-to-Talk -> STT -> Turn 1 -> wait -> Turn 2`).

### Разрыв 2 (Потеря +400–2500 мс на каждый клик): Блокирующий LLM Safety Decider
- В `config.py` и `BENCHMARKS.md` видно: `risk_fast_path` пропускает проверку LLM-десайдера только для `press #N` и `type #N`, но **каждый пиксельный `click X Y` ждёт отдельный сетевой запрос к `decider = "openai:gpt-6-luna"`** (+400 мс медиана, до 2.5 с таймаут).
- Дополнительно `verify_done` и `replan_check` делают лишние сетевые запросы с картинками на каждый ход.

### Разрыв 3 (Потеря +500–1200 мс на каждый элемент): Двойной вызов модели в `LiveAgent`
- В `src/rafi/live/agent.py` (`tool_act`) live-модель обязана писать `@"target"`, а затем `_resolve_line` ищет его в `AX` или вызывает **вторую** vision-модель (`ProviderGrounder`) на каждый элемент по очереди, внутри `act_lock`.
- При использовании быстрой OpenAI-совместимой VLM (DeepSeek V4.1 Flash отлично попадает по сетке `NORM1000` и знает `#N` из AX-таблицы) этот второй запрос избыточен.

### Разрыв 4 (Скрытый тормоз для быстрых провайдеров): `OpenAICompatibleProvider` не применяет скоростные настройки DeepSeek на сторонних хостах
- `src/rafi/providers/deepseek.py` ставит `NORM1000` и `thinking: {"type": "disabled"}` **только** для вендора `deepseek` (`https://api.deepseek.com`).
- Если подключить DeepSeek V4.1 Flash через более быстрые OpenAI-совместимые хосты (DeepInfra, Fireworks, Baseten, OpenRouter — где скорость 300–850 tok/s вместо ~80–120 tok/s), `OpenAICompatibleProvider` **не отключит thinking** и может использовать неверную систему координат.

### Разрыв 5 (Баг для русского языка): `match_ax` в `src/rafi/live/resolve.py:100` вырезает кириллицу
- В функции `words(text)` написано `re.findall(r"[a-z0-9]+", text.lower())`.
- Любые русские названия кнопок, полей и голосовые описания (*«Отправить»*, *«Поиск»*, *«Настройки»*) превращаются в пустой список `[]`, ломая мгновенный поиск по Accessibility Tree и сбрасывая каждый клик в медленный LLM-граундер.

### Разрыв 6: Нет пакетного исполнения действий и нет явной оптимизации под Prefix KV-Cache
- DeepSeek V4.1 Flash (`1214`) имеет асимметричный 8B prefill и дешёвый FP4 KV-cache — системный промпт + словарь команд должны быть строго неизменным префиксом, а батч безопасных команд (`click + type + press`) должен уходить клиенту без лишних пауз между строками.

---

## 3. Конкретный план доработки (Roadmap)

### Этап 1: Быстрые победы и настройка базы (1–2 часа)
1. **Профили OpenAI-совместимых провайдеров (`src/rafi/providers/openai_compatible.py` + `config.py`):**
   - Добавить удобный выбор любого OpenAI-совместимого провайдера/модели (DeepSeek API, DeepInfra, Fireworks, Baseten, OpenRouter, local vLLM/SGLang/Ollama).
   - Автоматически применять `thinking: {"type": "disabled"}` (или `reasoning_effort: "none"`) и `NORM1000` для семейств DeepSeek Flash на **любом** OpenAI-совместимом `base_url`.
   - Поднять HTTP/2 connection pooling и прогрев TLS-соединения при старте сессии.
2. **Починить кириллицу в `src/rafi/live/resolve.py`:**
   - Заменить `[a-z0-9]+` на Unicode-совместимую токенизацию (`r"[^\W_]+"` / `re.UNICODE`) + добавить русские стоп-слова и роли (`кнопка`, `поле`, `поиск`, `ссылка`, `вкладка`, `первый`, `второй`...).
3. **Ускорить Safety Gate («Zero-Latency Safe Path»):**
   - Вынести детерминированную проверку опасных действий (отправка, удаление, оплата, терминал, системные шорткаты, пароли) в локальный быстрый слой (0–2 мс).
   - Обычные навигационные клики/скроллы/фокус в некритичных приложениях исполнять без ожидания внешнего LLM-десайдера (с опциональным режимом `risk_check = "fast-local"`).

### Этап 2: Главная фича — `OpenAICompatLiveBackend` (одновременные видео + голос + действия для DeepSeek V4.1 Flash и любых OpenAI-compatible VLM)
Создать модуль `src/rafi/live/openai_compat_live.py`, реализующий интерфейс `LiveBackend` внутри существующего `LiveAgent`:
1. **Параллельный аудио-контур (всегда слушает, пока идут действия):**
   - Непрерывный поток PCM -> локальный VAD (Silero/energy) + ультра-быстрый streaming STT (Deepgram Streaming / локальный Whisper-MLX / `Qwen3-ASR`).
   - Обнаружение начала речи во время работы агента (`barge-in`) мгновенно шлёт `LiveEvent("interrupted")` + `tool_cancel` и **рвёт активный HTTP SSE-стрим к модели**.
2. **Непрерывный видео-контур:**
   - Берёт кадры из `FrameRing` (change-gated, 1–4 FPS, до 1280px JPEG), держит свежий кадр в памяти — **0 мс на съёмку**.
   - Авто-триггер следующего шага: как только действие выполнилось и экран изменился (или через короткий settle ~150–250 мс), следующий SSE-запрос к DeepSeek уходит автоматически с новым кадром и тем же кэшированным префиксом промпта.
3. **Построчный потоковый диспатч (`Line-by-Line SSE -> LiveEvent("tool_call")`):**
   - Модель пишет компактные строки команд (`click 420 180`, `type "hello"`, `press enter`, `say "Готово"`) с поддержкой прямых `NORM1000`-координат и `#N` AX-элементов (без двойного вызова граундера!).
   - Каждая завершённая строка в SSE-стриме **немедленно** уходит на выполнение, пока модель ещё дописывает следующие строки.
4. **Опциональный голосовой ответ (Streaming TTS):**
   - Если модель выдала `say "..."` при `speak=True`, фраза уходит в быстрый streaming TTS и проигрывается параллельно (с мгновенным обрывом при barge-in).

### Этап 3: Бенчмаркинг скорости и полировка под «вау-эффект»
1. Прогнать встроенный `scripts/bench_speed.py` и замерить реальный end-to-end (речь -> первый клик -> завершение задачи) на:
   - `deepseek:deepseek-flash` (официальный API)
   - `DeepSeek-V4.1-Flash` через DeepInfra / Fireworks / OpenRouter
   - Сравнить с базовым `Gemini Live`.
2. Оптимизировать разрешение/качество JPEG (1024px vs 1280px, quality 60 vs 70) и частоту кадров `burst_fps` для минимального TTFT без потери точности кликов.
3. Добавить переключение OpenAI-совместимого провайдера и модели прямо в UI/настройки приложения.
