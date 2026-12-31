# FINAL REPORT — оптимизация MxGram

**Ветка:** `optimization/deepseek` (worktree `C:/Users/canye/Downloads/v/mxgram-opt`), база `d083f9d`.
**Ограничения соблюдены:** `main` и `test/mx70-delete-diag` не изменялись, merge/force push не выполнялись, существующие функции/история/текст/качество медиа не сокращались, Stage 7e (бэкап) и Stage 10 (P0-5) не реализовывались (требуют согласования).

---

## 1. Выполненные оптимизации

### Stage 1 — P1-2 (`TLParser.swift`)
- `applyTTLIndicator`: ранний `guard shouldApply else { return (message, entities) }` — сохраняет `nil` entities и не читает defaults впустую.
- `stripTTLMessage`: сравнение эффективных количеств entities (`?? 0`) вместо `nil` vs `[]`.
- **Эффект:** сообщения без entities больше не помечаются `modified` при `disableForwardRestriction`/`MxAntiSelfDestruct`; устранены лишняя пересборка ответа и повторный парсинг Telegram.

### Stage 2 — P0-4 (`TLParser.swift`, `UIHooks.xm`)
- `MxMessageEditedRealtime` публикуется через `DispatchQueue.main.async`.
- `handleMessagesChanged:` получил guard `!NSThread.isMainThread` → main.
- **Эффект:** устранён off-main доступ к `ASDisplayNode`/`UIView` из сетевого потока.

### Stage 3 — P0-3 (`TLParser.swift`)
- `selfDestructingMessageIds` → `selfDestructIdsByAccount: [Int64: Set<Int32>]` под `NSLock` (`selfDestructLock`).
- Хелперы `rememberSelfDestructingMessage`, `isSelfDestructingMessageId` (объединение по всем аккаунтам — прежняя семантика), `adoptUnscopedSelfDestructIds` (перенос id из ключа 0 при подтверждении аккаунта), `clearSelfDestructIds` (очистка только своего аккаунта при `clearAccountMapping` и `logout`/`account_removed`).
- **Эффект:** устранена гонка данных; жизненный цикл без искусственного лимита количества записей; изоляция аккаунтов сохранена.

### Stage 4 — P0-2 (`TLParser.swift`)
- `import ObjectiveC`; статические `NSRegularExpression` (`msgIdDescRegex`, `rawValueIdRegex`, `messageIdFallbackRegex`, `dumpMessageIdRegex`) + `firstInt32Group`.
- `getMessageId(from:)`: Mirror-путь первым, description/dump-фолбэки только при неудаче Mirror.
- Кэш `msgId`/`peerKey` на узле через associated object (`MxNodeCacheEntry`), **weak-ссылка на item** (`entry.item === item`) — защита от `ObjectIdentifier` reuse (исправлено отдельным коммитом `62e756d`).
- `getMessageIdFromNode`/`getMessagePeerKeyFromNode` используют кэш; regex-фолбэк без `dump`.
- **Эффект:** убраны компиляции regex и `dump()` из layout-пути каждого ChatMessage-узла.

### Stage 5a — P0-1a (`TLParser.swift`)
- `_deletedIds`/`_loaded` под `deletedIdsLock`; `isDeletedMessage` больше не использует `deletedQueue.sync`.
- `rememberDeletion`: вставка/вытеснение под локом, COW-снимок, `scheduleDeletedIdsPersist` (serial `deletedIdsPersistQueue`, coalescing, FIFO).
- `loadPersistedIds` на `deletedIdsPersistQueue`, объединение через `formUnion` (не перетирает конкурентные вставки); fallback по `_deletedLogCache`.
- **Эффект:** главный поток при `isDeleted` не блокируется за `deletedQueue`-барьером.

### Stage 5b — P0-1b (`TLParser.swift`, `Hooks.xm`, `Headers.h`)
- `mxIOQueue` (serial, utility), `mxIOLock`, `mxIOPending`/`mxIOGeneration`/`mxIOWrittenGeneration`/`mxIOWorkerActive`, `MxPendingJSONWrite`, `mxWriteJSONNow`, `mxScheduleJSONSave` (coalescing + generation guard), `mxScheduleIOBlock`, `mxDrainIOWrites`, `@objc flushPendingWrites`.
- Все `mxSaveJSON` внутри barrier-блоков заменены на `mxScheduleJSONSave` (COW-снимки); `mxSaveJSON` оставлен для одноразовых миграций.
- `writeEditHistoryLocked` — `UserDefaults.set` на `mxIOQueue` с coalescing; `toggleSkipPeerForDeleted` — запись вне барьера.
- Удаление файлов `photo_previews` в `clearPhotoPreviews`/`clearAccountMapping` — через `mxScheduleIOBlock` (после drain JSON-записей).
- Flush при `UIApplicationDidEnterBackgroundNotification`.
- **Эффект:** сериализация/запись не выполняются под барьерами `deletedQueue`/`editQueue`/`peerNameQueue`; generation counters исключают перезапись устаревшими снимками; `.atomic` сохраняет валидный файл при kill.

### Stage 5c — P1-4 / P1-3 partial (`TLParser.swift`)
- Кэш `_postboxMediaDirsCache` под `accountMapQueue`; инвалидация в `registerAccountContext` (create/update) и `clearAccountMapping`; `forceRefresh` + ленивая ревалидация.
- `persistPhotoPreviewFromPostbox` разделён на `persist…` (кэш + retry) и `copyPhotoPreviewFromPostbox` (лимит 8 МБ, без ресайза/ухудшения качества).
- `recordDeletedLogEntry`: ref читается коротким `deletedQueue.sync`, копирование файла — **до** барьера; в барьере только in-memory; редкая гонка закрыта `deferredPreviewRef`.
- **Эффект:** файловый I/O превью и обход ФС не выполняются под барьером.

### Stage 6 — P1-17, P1-1 (`TLParser.swift`, `Hooks.xm`, `Headers.h`)
- **6a:** `MxFeatureFlags` + `featureFlagsLock` (`NSLock`), `refreshFeatureFlags()` (из `Hooks.mxRefreshHooksPrefs` и на `DidBecomeActive`), `featureFlags()`, `isAntiRevokeOrAutoDeleteEnabled`, `isStripForwardsEnabled`; на снимок переведены горячие проверки (`stripTTLMedia`, `stripNoForwards`, `stripNoForwardsFromFullChat`, `applyTTLIndicator`, `stripTTLMessage`, `neutralizeDeletions`, `stripAntiSelfDestruct`, `cacheSnapshotIfNeeded`, `cacheSnapshots`, `trackVersions`, `recordShortFormOriginal`, ветки `updateShortMessage`/`updateShortChatMessage`, аксессоры флагов).
- **6b:** `stripAntiSelfDestruct` получил `parsedFlag`; `handleResponse:functionID:didParse:`, `stripAntiSelfDestruct:didParse:`; raw `neutralizePayload` вызывается только при `!didParse && !parsed`; `MTProto.parseMessage:` декомпрессит gzip один раз, сначала parsed-путь, raw fallback — только для неразобранного payload.
- **Эффект:** убран полный 4-байтовый скан для всех успешно разобранных ответов/push; устранена двойная gzip-декомпрессия; ~12 чтений `UserDefaults` на ответ заменены одним снимком под локом.

### Stage 7 — P1-18, P1-15, P1-5, P1-7 (`TLParser.swift`, `SideloadAppGroupFix.xm`)
- **7a:** NSE-маркеры удаления импортируются при `MxAntiRevoke || MxAntiAutoDelete`.
- **7b:** `deletedIdsKeyMessageId(_:)` — разбор id без `split`/аллокаций; семантика вытеснения сохранена.
- **7c:** `mxSharedAppGroupDefaults` кэширует экземпляр `NSUserDefaults` по group под `@synchronized`.
- **7d:** `edit_history.json` (`versions`/`dates`) — приоритетное чтение, fallback на старые ключи `UserDefaults` и миграцию 1.4.3; запись на `mxIOQueue`; **dual-write** в старые ключи для безпотерьного отката.
- Stage 7e (бэкап) не реализовывался — требует согласования.

### Stage 8 — P1-8, P1-9, P1-16, P1-12, P1-14 (`UIHooks.xm`, `TLParser.swift`)
- **8a:** `mxNodeFlagsForClass` — atomic last-class cache перед `os_unfair_lock`/`CFDictionary`.
- **8b:** `mxUpdateChatDeletedPill` — кэш `(account, peer, enabled, count)` в associated object; `viewDidLayoutSubviews` не читает журнал при неизменном состоянии.
- **8c:** `activeMessageNodesById` (`NSMapTable strongToWeakObjectsMapTable`) — `handleMessagesChanged` для удалений берёт только нужные узлы (полный обход — только для `becomeActive`).
- **8d:** `loadPersistedIds` прогревает `_peerNames`/`peerAvatars` на `peerNameQueue`.
- **8g:** `ChatControllerImpl`: `mxEnsureChatObservers`/`mxRemoveChatObservers` (идемпотентно), подписка в `viewDidLoad`/`viewWillAppear`, отписка в `viewWillDisappear`/`dealloc`.
- Не реализованы: 8e (асинхронный thumbnail), 8f (ленивый журнал/кэш дат), 8h (`INPreferences`) — см. раздел 3.

### Stage 9 — P2 (`Hooks.xm`, `UIHooks.xm`, `TLParser.swift`, `MxDownloadBoost.m`, `GhostExceptions.m`, `Mx.m`)
- **9a:** 2-аргументный хук `NSNotificationCenter postNotificationName:object:`.
- **9b:** `ASControlNode` — проверка `sMxConfirmCalls` до `accessibilityLabel`.
- **9c:** `_mxGestureAttached` → `atomic_bool sMxGestureAttached`.
- **9d:** `MxDownloadBoost +install` — скан классов на глобальной очереди, swizzle/наблюдатель на main.
- **9f:** `mxContextForService` кэширует `Ivar`; `accountCtx` вычисляется лениво только для нужных function ID.
- **9l:** маска `flags` больше не применяется к `flags2`.
- **9m:** интерполяция в `diag(...)` на горячем пути обёрнута в `if diagEnabled`.
- **9o (частично):** `GhostExceptions.m` — счётчик для лога читается под локом.
- **9p:** `Mx.m fetchAnnouncement` — кэш ответа на 1 час в памяти.

---

## 2. Исправленные проблемы P0/P1/P2

**P0:** P0-1 (5a/5b/5c), P0-2 (Stage 4 + `62e756d`), P0-3 (Stage 3), P0-4 (Stage 2). **P0-5 не реализован** (Stage 10, требует согласования).
**P1:** P1-1 (6b), P1-2 (Stage 1), P1-4 (5c), P1-5 (7c, частично), P1-7 (5b + 7d), P1-8 (8a), P1-9 (8b), P1-12 (8d), P1-14 (8g), P1-15 (7b), P1-16 (8c), P1-17 (6a), P1-18 (7a).
**P1 частично/не реализованы:** P1-3 (I/O вынесено и кэш каталогов — 5c; даунскейл и автоочистка сирот не делались — требуют согласования), P1-6 (все записи вынесены и coalesced — 5b; объединение форматов снапшотов не делалось), P1-10 (8f — не реализовано), P1-11 (8e — не реализовано), P1-13 (8h — не реализовано), P1-19 (7e — не реализовано, требует согласования).
**P2:** исправлены P2-1, P2-2, P2-3, P2-4, P2-6, P2-12, P2-13, P2-15 (частично), P2-16. Не исправлялись: P2-5, P2-7 (уже гейтировано/кэш в 7c), P2-8, P2-9, P2-10, P2-11 (согласование), P2-14 (не удалять функции), P2-17/P2-18 (продуктовые решения).

---

## 3. Оставшиеся проблемы и причины

- **P0-5 (Stage 10):** требует продуктового решения по multi-account/cold start, высокий риск регрессий Anti-Delete — не реализовано без согласования.
- **P1-19 / Stage 7e:** изменение поведения резервного копирования запрещено без согласования.
- **P1-3 (даунскейл/автоудаление сирот):** ухудшение качества медиа и автоудаление пользовательских данных запрещены; оставлено только безопасное вынесение I/O и кэш.
- **P1-10, P1-11, P1-13:** UI-изменения (ленивый журнал, асинхронный thumbnail, сужение `INPreferences`) требуют компиляции и проверки на устройстве; `INPreferences` — ещё и продуктового решения по Siri.
- **P2-9, P2-10:** требуют отдельного профилирования и более сложных изменений; P2-11/P2-17/P2-18 — изменения пользовательского поведения.
- **Непроверенные на устройстве:** корректность работы всех новых кэшей, flush при реальном уходе в фон, kill-тест, NSE, Postbox-превью, dealloc-хук `ChatControllerImpl`, `INPreferences`.

---

## 4. Архитектура до и после

**До:** состояние и персистентность были сосредоточены в `deletedQueue`/`editQueue`/`peerNameQueue` с синхронным JSON/UserDefaults I/O под барьерами; UI-поток делал `deletedQueue.sync` в `-layout`; `getMessageId` компилировал regex и вызывал `dump()` в layout; `selfDestructingMessageIds` без лока; `MxMessageEditedRealtime` с сетевого потока; `neutralizePayload` сканировал весь payload и декомпрессил gzip дважды; `UserDefaults` использовался как основное хранилище растущих данных; наблюдатели `NSUserDefaultsDidChangeNotification` выполняли работу на каждую внутреннюю запись.

**После:** выделен единый serial `mxIOQueue` с generation counters, coalescing и flush при уходе в фон; `deletedQueue`/`editQueue`/`peerNameQueue` барьеры содержат только in-memory операции; `isDeleted` использует отдельный `deletedIdsLock`; `selfDestructingMessageIds` — account-scoped под `NSLock`; кэш `msgId`/`peerKey` на узле (weak item); `MxMessageEditedRealtime` — main; снимок флагов настроек; raw-скан только для неразобранных payload, одна gzip-декомпрессия; Postbox-каталоги кэшируются; edit history пишется в файл + dual-write в старые ключи; UI-хуки используют атомарный кэш классов, кэш pill и индекс узлов; добавлены 2-арг. хук уведомлений, фоновый скан классов, ленивый `accountCtx`.

---

## 5. Ожидаемые улучшения (без выдуманных процентов)

- **CPU/нагрев:** устранены подтверждённые горячие пути (regex+dump в layout, полный скан payload для разобранных ответов, двойная gzip-декомпрессия, лишняя пересборка сообщений без entities, лишние обходы узлов). Количественный эффект — только по Instruments.
- **Плавность:** меньше работы на главном потоке в layout/прокрутке (`isDeleted` без `deletedQueue.sync`, кэш pill, кэш msgId, быстрый кэш флагов классов).
- **RAM:** без новых лимитов; снижены аллокации (COW-снимки, статические regex, отсутствие `split`, атомарный кэш флагов); рост `selfDestructingMessageIds` ограничен жизненным циклом аккаунта (очистка при logout/remove), а не искусственным лимитом.
- **Батарея/диск:** меньше синхронного I/O под барьерами, coalescing записей, кэш Postbox-каталогов, кэш shared defaults, кэш анонсов, меньше работы наблюдателей.
- **Стабильность:** устранены гонка `selfDestructingMessageIds`, off-main UIKit, риск `ObjectIdentifier` reuse; generation counters исключают перезапись устаревшими снимками; `.atomic` сохраняет файлы при kill.

Все утверждения об улучшениях — качественные/архитектурные; **реальные проценты не измерялись**.

---

## 6. Тесты и сборки

- Python: **`Ran 251 tests in 0.668s — OK (skipped=1)`** (добавлены тесты Stage 1–9).
- Нативные ObjC-тесты (`tests/*.m`) — **не выполнялись** (нужен macOS).
- Codemagic:
  - Stage 0–3: build `6b365f78c76d6478d55038ea`, коммит `86fdc3b` — finished, success, `mxgram_55_artifacts.zip` (1 193 281 B).
  - Stage 4: build `6b3660ea9caacd3d6d85fdee`, коммит `83526f0` — finished, success, `mxgram_56_artifacts.zip` (1 192 570 B).
  - Stage 5a: build `6b3662a4ceca346a1b8b115d`, коммит `c6c2ab5` — finished, success, `mxgram_57_artifacts.zip` (1 194 120 B).
  - Stage 5b: build `6b36641638c27cd326481350`, коммит `0c4e8df` — finished, success, `mxgram_58_artifacts.zip` (1 199 351 B).
  - Stage 5c: build `6b3665aeac3255a873435387`, коммит `42d2d5f` — finished, success, `mxgram_59_artifacts.zip` (1 201 816 B).
  - **Stage 6–9 и финальная сборка (новый аккаунт/приложение Codemagic `6b366db7d34d15045f4e68de`):**
    - build `6b366dd90270e74c4687d383` (коммит `6ce8f9f`) — **failed** на `Build Mx.dylib` из-за необъявленных селекторов `%new`-методов в `UIHooks.xm`; исправлено коммитом `ba1430a`.
    - build `6b366f9359f7fdeb3203ebc7` (коммит `ba1430a`) — **finished**, все шаги `success`, артефакт `mxgram_2_artifacts.zip` (1 204 307 B). **Компиляция Stage 6–9 подтверждена.**
- Успешная компиляция и Python-тесты **не доказывают** работоспособность на физическом iPhone.

---

## 7. Коммиты ветки `optimization/deepseek`

| Коммит | Содержание |
|---|---|
| `8f722ff` | docs: AUDIT.md, OPTIMIZATION_PLAN.md, PROGRESS.md |
| `0eb130a` | Stage 1 / P1-2 |
| `7624616` | Stage 2 / P0-4 |
| `86fdc3b` | Stage 3 / P0-3 |
| `83526f0` | Stage 4 / P0-2 |
| `c6c2ab5` | Stage 5a / P0-1a |
| `0c4e8df` | Stage 5b / P0-1b |
| `42d2d5f` | Stage 5c / P1-4 |
| `0bea51b` | docs: Stage 5c build record |
| `62e756d` | Stage 4 follow-up: weak item в кэше узла |
| `9f4e966` | Stage 6 / P1-17, P1-1 |
| `6767e32` | Stage 7 / P1-18, P1-15, P1-5, P1-7 |
| `ec6f6b8` | Stage 8 / P1-8, P1-9, P1-16, P1-12, P1-14 |
| `e01be7d` | Stage 9 (P2) |

Последняя успешная сборка: `6b366f9359f7fdeb3203ebc7` (коммит `ba1430a`, Stage 6–9), артефакт `mxgram_2_artifacts.zip`. Ранее: `6b3665aeac3255a873435387` (Stage 5c). Компиляция всех этапов Stage 0–9 подтверждена; проверка на физическом iPhone не выполнялась.

---

## 8. Чек-лист тестирования на физическом iPhone

1. **Сборка:** включить биллинг Codemagic, собрать `optimization/deepseek` (workflow `build-mx-dylib`), установить IPA с `Mx.dylib`.
2. **Stage 1:** получить обычные текстовые сообщения без форматирования при включённых `disableForwardRestriction`/AntiSelfDestruct — проверить отсутствие лишней перезагрузки/перерисовки (Instruments), корректность TTL-маркера.
3. **Stage 2:** массово редактировать сообщения при Main Thread Checker — нет обращений к UIKit вне main; бейдж редактирования обновляется.
4. **Stage 3:** TTL-медиа под нагрузкой + прокрутка (TSan/краши); logout/удаление одного из двух аккаунтов — id другого аккаунта не затронуты.
5. **Stage 4:** прокрутка/открытие чата — маркеры удаления, бейджи редактирования, подсветка из журнала; переиспользование ячеек (быстрая прокрутка) — нет чужих id/бейджей.
6. **Stage 5a/5b:** 100+ удалений и 20+ фото — нет фризов; убить приложение во время серии — `deleted_log.json`, `edited_log.json`, `pending_photo_refs.json`, `msg_snapshots*.json` валидны; уход в фон — flush; после рестарта журнал/маркеры сохранены; проверить `MxDeletedMsgIdsByAccount`.
7. **Stage 5c:** удалить фото при включённых превью — превью в журнале; смена/удаление аккаунта — кэш каталогов инвалидируется; проверить отсутствие регрессии при отсутствии Postbox-файла.
8. **Stage 6:** Anti-Delete в приватном чате, группе, канале; `updates.getDifference`/`channelDifference` после сворачивания; Anti-Edit A→B→A; TTL/NoForwards; переключение настроек применяется сразу (снимок флагов обновляется по уведомлению/foreground); unknown layer fallback.
9. **Stage 7:** NSE-уведомление об удалении при включённом только `MxAntiAutoDelete`; 1100 удалений (вытеснение id); журнал правок после перезапуска; откат на предыдущую сборку — новые правки видны (dual-write); проверить `edit_history.json`.
10. **Stage 8:** плавность прокрутки чата (Time Profiler), отсутствие лишних чтений журнала в `viewDidLayoutSubviews` (кэш pill обновляется после удаления/очистки/смены аккаунта); открытие/закрытие 50 чатов — нет роста наблюдателей; первое открытие журнала/защиты — JSON не парсится на main.
11. **Stage 9:** скриншот при `MxDisableScreenshotNotification` (в т.ч. 2-арг. путь); кнопки звонка при `sMxConfirmCalls` off/on; загрузка boost при включённой опции (скан не блокирует main); анонсы в настройках (кэш 1 ч, обновление по истечении); Siri/Intents не затронуты (8h не менялся).
12. **Регрессии функций:** Ghost Mode и подфункции, исключения, Read on Reply, Keep Voice Unplayed, профиль-лог, защита чатов, fake location/device, V2V, FilePicker, App Group, экспорт/импорт настроек, светлая/тёмная тема, ru/en локализация.
13. **Длительный прогон (2 ч):** RSS, Leaks, рост `mx_data`, размер JSON, отсутствие осиротевших файлов (автоочистка не вводилась).

---

## 9. Откат изменений

- **Весь этап:** `git revert <commit>` (см. таблицу коммитов).
- **Stage 7d (edit history):** откат `git revert 6767e32` безопасен — новые записи дублировались в старые ключи `UserDefaults` (`MxEditHistoryByPeer`/даты), старая сборка их увидит; файл `edit_history.json` остаётся на диске и игнорируется старой сборкой (не удаляется).
- **Stage 5b (I/O-очередь):** откат возвращает синхронные записи под барьерами; форматы файлов не менялись, потери данных нет.
- **Stage 5c:** откат возвращает Postbox-скан под барьер; файлы превью и формат `file:` не менялись.
- **Stage 3:** откат возвращает глобальный `Set` без лока (исходное поведение); данные in-memory, персистентных изменений нет.
- **Stage 4:** откат возвращает regex/dump-путь; кэш in-memory, персистентных изменений нет.
- **Stage 1, 2, 6, 8, 9:** откат по коммитам; персистентные форматы не менялись (кроме 7d).
- После отката — пересобрать в Codemagic и прогнать `python -B -m unittest discover -s tests -p "test_*.py"`.
