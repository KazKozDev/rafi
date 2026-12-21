# Анализ GitHub-репозиториев: на какой базе строить свой аналог OpenAI Rafi

Дата анализа: 21 декабря 2026

## 1. В чём главная проблема большинства «клонов Rafi»

Главная фишка OpenAI Rafi — **настоящий параллельный full-duplex мультимодальный цикл**:
1. **Непрерывный видеопоток экрана** (без пауз на «сделать скриншот -> подождать»).
2. **Непрерывный двусторонний голос** (слушает и говорит одновременно, мгновенный barge-in / перебивание на полуслове).
3. **Неблокирующее параллельное выполнение действий** (мышь/клавиатура работают в фоне, не замораживая голос и зрение, и мгновенно отменяются при перебивании голосом или движении физической мыши).

Большинство свежих «клонов» и классических computer-use репозиториев (`saadkamal/opensky`, `Agent-S`, `Self-Operating-Computer`, `Open-Interface`, `UI-TARS Desktop`) **не реализуют этот паттерн**. Под капотом у них старый последовательный цикл:
`Whisper STT -> скриншот -> блокирующий запрос в VLM -> клик -> новый скриншот`.

---

## 2. Сравнительная таблица реальных кандидатов на GitHub

| Репозиторий | Стек | Живой видеопоток | Full-duplex голос | Параллельные (non-blocking) действия | Нативный macOS OS-слой (ScreenCaptureKit / AX / Overlay) | Вердикт |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **[pipecat-ai/pipecat](https://github.com/pipecat-ai/pipecat)** | Python | Да (WebRTC / фреймы) | Да (Gemini Live, OpenAI Realtime, VAD, barge-in) | Да (`NON_BLOCKING` async tools + `cancel_on_interruption`) | Нет (нужно прикрутить) | **Лучшее ядро/оркестратор** |
| **[walidboulanouar/rafi](https://github.com/walidboulanouar/rafi)** | Swift + Python | Частично (стрим кадров) | Частично (есть Gemini Live duplex) | Частично (построчный стрим действий) | Да (меню-бар, оверлей, `Esc`, захват экрана) | **Лучшая быстрая стартовая база 2-в-1 под macOS** |
| **[mediar-ai/fazm](https://github.com/mediar-ai/fazm)** | Swift / SwiftUI | Да (`ScreenCaptureKit` + frame-drop <200 мс) | Частично (`AVAudioEngine`, но turn-based мозг) | Нет (блокирующий LLM-мост) | Лучший (`ScreenCaptureKit` + `AXUIElement` + `CGEvent`) | **Лучший донор нативного macOS-клиента** |
| **[Steelman-Labs/dexter](https://github.com/Steelman-Labs/dexter)** | Python / MLX / CUDA | Да (поток кадров -> курсор) | Нет | Да (быстрый VLA-манипулятор 0.8B) | Частично (клиент мыши/MCP) | **Лучший модуль «рук» (VLA-исполнитель)** |
| **[livekit/agents](https://github.com/livekit/agents)** | Python / Node / Swift | Да (WebRTC video/screen tracks) | Да (WebRTC full-duplex) | Да (async tools + data channels) | Нет (только клиенты) | **Альтернатива Pipecat, если нужен масштабируемый WebRTC** |
| **[trycua/cua](https://github.com/trycua/cua)** | Python / Rust / TS | Да (`media wire v2`, H.264/Opus over QUIC) | Транспорт готов, мозг внешний | Да (Cua Driver + `cua-spacesd`) | Да (через песочницу / VM) | **Лучший выбор, если нужна изоляция в VM/контейнере** |
| **[reagent-systems/apparatus](https://github.com/reagent-systems/apparatus)** | TS / Python / Linux VM | Да (live-виджет VM) | Да (full-duplex voice) | Да (фоновые циклы в VM) | Только Linux VM | **Хороший референс UX перехвата контроля в VM** |
| **[sgl-project/sglang-omni (`examples/sglive`)](https://github.com/sgl-project/sglang-omni/tree/main/examples/sglive)** | Python / FastAPI / SGLang | Нет (скриншот-исполнитель в каскаде) | Опционально (`MiniCPM-o 4.5`) | Прерывание через gateway | Playwright + базовый десктоп | **Хорош для 100% self-hosted open-weights, но каскадный** |
| **[saadkamal/opensky](https://github.com/saadkamal/opensky)** | JS / TS | Нет | Нет (STT-команды) | Нет (turn-based) | Оверлей меток | **Не брать за базу** |

---

## 3. Детальный разбор лучших баз для доработки

### Вариант A (Рекомендуемый — «Золотая архитектура»): `Pipecat` (мозг + мультимодальность) + нативный macOS-слой из `Fazm` / `Rafi` + `Dexter-1` / `AXUIElement` (руки)

Почему эта связка ближе всего к настоящему Rafi:
1. **Ядро реального времени — [pipecat-ai/pipecat](https://github.com/pipecat-ai/pipecat):**
   - Фрейм-ориентированный асинхронный пайплайн: аудио, видеокадры экрана и вызовы инструментов текут параллельно как независимые фреймы.
   - Готовая поддержка **Gemini Live API** (`GeminiLiveLLMService` с `gemini-live-duplex-1` / `gemini-4-live`), который **нативно** принимает 1 FPS видео с экрана + full-duplex аудио и поддерживает **`behavior: NON_BLOCKING` function calling** (см. официальный пример [`examples/realtime/realtime-gemini-live-async-tool.py`](https://github.com/pipecat-ai/pipecat/blob/main/examples/realtime/realtime-gemini-live-async-tool.py) и стартер [`pipecat-ai/gemini-live-web-starter`](https://github.com/pipecat-ai/gemini-live-web-starter)).
   - Встроенное управление перебиваниями (`cancel_on_interruption`), расписанием ответов тулов (`SILENT`, `WHEN_IDLE`, `INTERRUPT`) и состоянием сессии (`interaction_status`).
2. **Нативный захват и оверлей (macOS) — берём паттерны из [mediar-ai/fazm](https://github.com/mediar-ai/fazm) или [walidboulanouar/rafi](https://github.com/walidboulanouar/rafi):**
   - `ScreenCaptureKit` (`SCStreamOutput`) с **frame-drop политикой** (если предыдущий кадр ещё не ушёл — дропаем его, чтобы модель никогда не видела «прошлый» экран; задержка захвата <200 мс).
   - `AVAudioEngine` с аппаратным эхоподавлением (AEC), чтобы агент не перебивал сам себя голосом из динамиков.
   - Прозрачное click-through окно-оверлей (рисовать стрелки, рамки, курсор агента поверх всех окон).
   - Глобальный монитор `CGEventTap`: движение физической мыши или двойной `Esc` мгновенно шлёт сигнал `ABORT_ACTION` в Python-пайплайн.
3. **Быстрые и точные «руки» (почему одного Gemini Live мало):**
   - Live-модели на 1 FPS отлично понимают контекст экрана и ведут живой диалог, но промахиваются по мелким координатам пикселей.
   - Решение — **двухуровневое исполнение (Dual-Speed):**
     - **Уровень 1 (быстрый и точный):** macOS Accessibility Tree (`AXUIElement`) + `CGEvent` — клик по реальной кнопке/полю по роли и тексту без гадания по пикселям.
     - **Уровень 2 (визуальный манипулятор для Canvas/игр/нестандартного UI):** локальная 0.8B VLA-модель **[Steelman-Labs/dexter](https://github.com/Steelman-Labs/dexter)** (Dexter-1, запускается даже на Apple Silicon через `--device mlx` или на GPU), которая берёт короткую подзадачу от Live-мозга (*«нажми Export»*) и доводит курсор по видеопотоку.

---

### Вариант B (Самый быстрый старт для форка одного репо): форк [`walidboulanouar/rafi`](https://github.com/walidboulanouar/rafi)

Если хочется взять **один** репозиторий, который уже собирается в `.app` на macOS и сразу работает из меню-бара:
- **Что уже есть:** Swift-клиент (разрешения, меню-бар, захват экрана, микрофон, оверлей, `Esc`) <-> локальный WebSocket <-> Python-мозг; уже есть черновая поддержка Gemini Live duplex и построчный стриминг действий.
- **Что нужно переписать/доработать в форке:**
  1. Убедиться, что захват экрана идёт через `ScreenCaptureKit` непрерывным потоком (1–2 FPS или change-gated по дельте кадров), а не скриншотом по запросу.
  2. Перевести Python-мозг на `google-genai` Live API с `NON_BLOCKING` function declarations и очередью `asyncio.Task` для действий (чтобы выполнение кликов не блокировало чтение/отправку аудио и видео).
  3. Добавить мгновенную отмену текущей задачи (`task.cancel()`) при двух событиях: `server_content.interrupted` (пользователь перебил голосом) и `USER_MOUSE_MOVED` (пользователь дёрнул мышью).
  4. Подключить `AXUIElement` (и опционально `Dexter-1`) для точного попадания по UI-элементам.

---

### Вариант C (Если нужна изоляция в VM / WebRTC / мультиплатформа): [`livekit/agents`](https://github.com/livekit/agents) + [`trycua/cua`](https://github.com/trycua/cua)

- **`trycua/cua`** даёт готовый `media wire v2` (H.264 видео + Opus аудио over QUIC) и безопасную песочницу/VM с `cua-spacesd` и драйвером ввода.
- **`livekit/agents`** (см. референсы `livekit-examples/vision-demo` и `livekit-examples/cloud-gaming`) даёт продакшн WebRTC-комнаты для видеопотока, голоса и data-channel команд управления.

---

## 4. Целевая архитектура нашего проекта (схема параллельных потоков)

Чтобы система работала именно как Rafi, внутри должно крутиться **4 независимых асинхронных контура**:

```text
[1. Screen Loop (Swift / ScreenCaptureKit)]
   1-2 FPS (JPEG / change-gated + frame-drop) ──┐
                                                 ├──▶ [Full-Duplex Live Brain]
[2. Audio Loop (AVAudioEngine + AEC)]            │    (Gemini Live API / Pipecat)
   PCM 16kHz in  ───────────────────────────────▶┤    - Видит экран непрерывно
   PCM 24kHz out ◀───────────────────────────────┤    - Слушает и говорит параллельно
                                                 │    - Шлёт NON_BLOCKING tool calls
[3. Action Worker (Async Task Queue)]            │
   tool_call (NON_BLOCKING) ◀────────────────────┘
   ├── Fast Path: AXUIElement / CGEvent / Hotkeys (<100 мс)
   ├── Visual Path: Dexter-1 (0.8B VLA) / Grounding model
   └── Overlay Path: draw_highlight / draw_arrow (без кликов)
   ──▶ шлёт FunctionResponse (SILENT / WHEN_IDLE) обратно в мозг

[4. Safety & Interrupt Bus (CGEventTap + VAD)]
   Физическое движение мыши / 2x Esc / перебивание голосом
   ──▶ мгновенный cancel() Action Worker + очистка аудио-буфера вывода
```

---

## 5. Ключевые ссылки на референсные репозитории

- **Pipecat (оркестратор):** https://github.com/pipecat-ai/pipecat
- **Pipecat Async Tool Example (Gemini Live):** https://github.com/pipecat-ai/pipecat/blob/main/examples/realtime/realtime-gemini-live-async-tool.py
- **Pipecat Gemini Live Web Starter (screen share):** https://github.com/pipecat-ai/gemini-live-web-starter
- **Google Gemini Live API Examples:** https://github.com/google-gemini/gemini-live-api-examples
- **Google Gemini Cookbook (NON_BLOCKING tools):** https://github.com/google-gemini/cookbook
- **Rafi (Swift + Python Rafi-клиент):** https://github.com/walidboulanouar/rafi
- **Fazm (нативный macOS ScreenCaptureKit + AXUIElement):** https://github.com/mediar-ai/fazm
- **Dexter-1 (0.8B VLA манипулятор мыши):** https://github.com/Steelman-Labs/dexter
- **LiveKit Agents:** https://github.com/livekit/agents
- **Cua (QUIC H.264/Opus + VM sandbox):** https://github.com/trycua/cua
- **Apparatus (full-duplex voice + Linux VM):** https://github.com/reagent-systems/apparatus
- **SGLive (SGLang-Omni каскад):** https://github.com/sgl-project/sglang-omni/tree/main/examples/sglive


---

## 6. Дополнение: архитектура под OpenAI-совместимые провайдеры и DeepSeek-V4.1-Flash (ставка на бешеную скорость)

### Почему `DeepSeek-V4.1-Flash` (обновление `1214`) — отличный выбор
- **Архитектура под скорость:** 552B MoE, но всего **8B активных параметров на prefill** и **16B на decode** (асимметричный CED) + сжатый FP4 KV-кэш (CSA2, ~890 байт/токен) и контекст **1M токенов**.
- **Нативный Vision:** понимает скриншоты и UI напрямую в том же backbone.
- **Parallel Tool Calls:** обновление `1214` добавило нативную поддержку параллельного вызова инструментов и показало сильные результаты на **OSWorld V2.1** и **Terminal-Bench 4.1**.
- **Реальная скорость генерации:** на быстрых OpenAI-совместимых провайдерах (DeepInfra, Fireworks AI, Baseten, Together, OpenRouter, официальный `deepseek-flash`) выдаёт **200–300+ tok/s в среднем и до 850+ tok/s в пике**.

### Главная инженерная задача и как её решить
Обычный OpenAI-совместимый `/v1/chat/completions` — это не WebRTC-стрим, а HTTP SSE request-response. Чтобы на нём получился **вау-эффект скорости и одновременности Rafi** (видео + голос + действия параллельно), нельзя строить простой цикл «снять скриншот -> подождать весь ответ -> кликнуть».

Нужны **5 обязательных механизмов**:
1. **Ring Buffer живого экрана (`ScreenCaptureKit` + frame-drop):** экран захватывается непрерывно в фоне, свежий сжатый кадр (1280px JPEG/WebP) уже лежит в RAM — **0 мс задержки** на получение кадра перед запросом.
2. **Построчный / потоковый диспатч действий (Line-by-Line SSE Execution):** не ждём окончания ответа модели — как только в SSE-стриме прилетела первая команда/tool-call дельта, курсор уже едет и кликает (при 300+ tok/s задержка до первого действия ~150–300 мс).
3. **Пакетные/параллельные действия (Parallel Tool Calls):** за один проход DeepSeek-V4.1-Flash выдаёт сразу связку действий (`click -> type -> enter`), сокращая число сетевых round-trip в 2–3 раза.
4. **Полностью независимый голосовой контур (Streaming STT + Streaming TTS + AEC):** микрофон слушает **всегда**, параллельно кликам. Как только пользователь говорит правку на лету — **Interrupt Bus** мгновенно отменяет текущий HTTP SSE-стрим и очередь кликов (`task.cancel()`), и тут же отправляет новый запрос с актуальным кадром из Ring Buffer.
5. **Выбор любого OpenAI-совместимого провайдера на лету:** единый `base_url` + `api_key` + `model` в конфиге (`DeepSeek API`, `DeepInfra`, `Fireworks`, `Baseten`, `OpenRouter`, локальный `vLLM` / `SGLang` / `Ollama`).

### Лучшая база на GitHub именно под этот стек
- **Основа №1 — форк [`walidboulanouar/rafi`](https://github.com/walidboulanouar/rafi):**
  - Уже поддерживает **OpenAI-совместимые провайдеры и DeepSeek** из коробки.
  - Уже использует **построчный стриминг действий (line-by-line execution)** ради минимальной задержки.
  - Уже имеет готовый нативный **macOS Swift-клиент** (меню-бар, оверлей, микрофон, захват экрана, `Esc`) + Python-мозг по WebSocket.
- **Что забираем в форк из других репо:**
  - Из [`mediar-ai/fazm`](https://github.com/mediar-ai/fazm) — `ScreenCaptureKit` с frame-drop политикой и быстрый слой `AXUIElement + CGEvent`.
  - Из [`sgl-project/sglang-omni/examples/sglive`](https://github.com/sgl-project/sglang-omni/tree/main/examples/sglive) — идею независимого **gateway-прослушивания с мгновенным прерыванием** (кстати, в самом SGLive по умолчанию на роль Act-модели стоит именно `DeepSeek V4.1 Flash`).
  - Из [`pipecat-ai/pipecat`](https://github.com/pipecat-ai/pipecat) — (опционально) готовый фрейм-движок для full-duplex аудио (VAD + эхоподавление + barge-in).
