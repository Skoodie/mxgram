# PROGRESS.md — реализация OPTIMIZATION_PLAN.md

**Ветка:** `optimization/deepseek` (worktree `C:/Users/canye/Downloads/v/mxgram-opt`, база `d083f9d`).
**Ограничения:** `main` и `test/mx70-delete-diag` не изменяются; коммиты только в `optimization/deepseek`; без merge/force push.

## Stage 0 — baseline (выполнено)

- [x] Создан отдельный git worktree и ветка `optimization/deepseek` от `d083f9d`.
- [x] `AUDIT.md` и `OPTIMIZATION_PLAN.md` сохранены в ветке; план скорректирован:
  - добавлен Stage 10 (P0-5) — только после отдельного согласования;
  - Stage 7d — двойная запись (файл + старые ключи `UserDefaults`) для безпотерьного отката миграции;
  - Stage 5b — generation counters, порядок записей, flush при уходе в фон;
  - составные ключи `accountId + peerId + messageId` (с namespace в peer-кодировке);
  - Stage 3 — жизненный цикл `selfDestructingMessageIds` без искусственного лимита (account-scoped + очистка при logout/remove);
  - Stage 7e (бэкап) — вынесен в «требует согласования», не реализуется.
- [x] Python-тесты до изменений: `Ran 198 tests in 0.499s — OK (skipped=1)`.
- [x] **Codemagic build Stage 0–3:** build `6b365f78c76d6478d55038ea` (ветка `optimization/deepseek`, коммит `86fdc3b`) — `finished`, все шаги `success` (`Verify Swift deletion owner resolution`, `Install Theos`, `Build Mx.dylib`, `Publishing`), артефакт `mxgram_55_artifacts.zip` (1 193 281 B). Компиляция Swift/ObjC подтверждена.
- [ ] Instruments baseline на физическом iPhone — **недоступно в текущем окружении**.

## Stage 1 — P1-2 `applyTTLIndicator` / ложный `modified` (выполнено)

- Изменён `Sources/tgapi/TLParser.swift`:
  - `applyTTLIndicator`: ранний `guard shouldApply else { return (message, entities) }` (сохраняет `nil`, не читает defaults впустую);
  - `stripTTLMessage`: сравнение эффективных количеств entities (`?? 0`).
- Добавлен тест `tests/test_optimization_stage1_ttl_indicator.py` (статический инвариант + логическая модель).
- Тесты: `Ran 202 tests in 0.788s — OK (skipped=1)`.
- Компиляция Swift (Theos/Codemagic) и iPhone-проверка — **не выполнялись** (недоступны в окружении).
- Откат: `git revert <commit Stage 1>`.

## Stage 2 — P0-4 main-thread `MxMessageEditedRealtime` (выполнено)

- Изменён `Sources/tgapi/TLParser.swift`: публикация `MxMessageEditedRealtime` обёрнута в `DispatchQueue.main.async`.
- Изменён `Sources/tgapi/UI/UIHooks.xm`: в начале `handleMessagesChanged:` добавлен guard `!NSThread.isMainThread` → `dispatch_async(main)`.
- Добавлен тест `tests/test_optimization_stage2_main_thread.py`.
- Тесты: `Ran 204 tests in 0.595s — OK (skipped=1)`.
- Компиляция и Main Thread Checker на iPhone — **не выполнялись**.
- Откат: `git revert <commit Stage 2>`.

## Stage 3 — P0-3 `selfDestructingMessageIds` lock + lifecycle (выполнено)

- Изменён `Sources/tgapi/TLParser.swift`:
  - `selfDestructingMessageIds` заменён на `selfDestructIdsByAccount: [Int64: Set<Int32>]` под `NSLock` (`selfDestructLock`);
  - helper'ы `rememberSelfDestructingMessage`, `isSelfDestructingMessageId` (объединение по всем аккаунтам — прежняя семантика), `adoptUnscopedSelfDestructIds` (перенос id из ключа 0 при подтверждении аккаунта), `clearSelfDestructIds` (очистка только своего аккаунта при `clearAccountMapping` и `invalidateConfirmedActiveAccount` для `logout`/`account_removed`);
  - искусственных лимитов количества записей не введено; `autoDeleteMessageIds`/`isMessageAutoDelete` не тронуты.
- Добавлен тест `tests/test_optimization_stage3_selfdestruct.py` (инварианты + модель жизненного цикла).
- Тесты: `Ran 210 tests in 0.577s — OK (skipped=1)`.
- Компиляция Swift/ObjC, TSan и проверка на iPhone — **не выполнялись**.
- Откат: `git revert <commit Stage 3>`.

## Stage 4 — P0-2 кэш `msgId`/`peerKey`, убрать regex/dump из горячего пути (выполнено)

- Изменён `Sources/tgapi/TLParser.swift`:
  - `import ObjectiveC`;
  - статические `NSRegularExpression` (`msgIdDescRegex`, `rawValueIdRegex`, `messageIdFallbackRegex`, `dumpMessageIdRegex`) + `firstInt32Group`;
  - `getMessageId(from:)`: Mirror-путь первым; description/dump-фолбэки — только при неудаче Mirror;
  - `MxNodeCacheEntry` + `cachedNodeNumber`/`storeNodeNumber` (associated object на узле, ключ — `ObjectIdentifier` элемента, без сильной ссылки на item);
  - `getMessageIdFromNode`/`getMessagePeerKeyFromNode` используют кэш; regex-фолбэк в `getMessageIdFromNode` — на статических regex, без `dump`.
- Добавлен тест `tests/test_optimization_stage4_msgid_cache.py`.
- Тесты: `Ran 213 tests in 0.571s — OK (skipped=1)`.
- **Codemagic build:** build `6b3660ea9caacd3d6d85fdee` (коммит `83526f0`) — `finished`, все шаги `success`, артефакт `mxgram_56_artifacts.zip` (1 192 570 B). Компиляция подтверждена.
- iPhone-проверка (Time Profiler, бейджи/маркеры) — не выполнялась.
- Откат: `git revert <commit Stage 4>`.

## Stage 5a — P0-1a лёгкий кэш `_deletedIds` (выполнено)

- Изменён `Sources/tgapi/TLParser.swift`:
  - `deletedIdsLock = NSLock()`, `deletedIdsPersistQueue` (serial, utility), `_deletedIdsPersistPending`/`_deletedIdsPersistInFlight` (только на очереди);
  - `isDeletedMessage` больше не использует `deletedQueue.sync` — только `deletedIdsLock`;
  - `rememberDeletion` выполняет вставку/вытеснение под локом, снимок COW и `scheduleDeletedIdsPersist` (вне лока; коалесцинговая запись в `UserDefaults` на serial-очереди, FIFO — последний снимок побеждает);
  - `loadPersistedIds` перенесён с `deletedQueue.async(flags: .barrier)` на `deletedIdsPersistQueue`, объединяет загруженное через `formUnion` (не перетирает конкурентные вставки); fallback по `_deletedLogCache` читает копию через `deletedQueue.sync`;
  - формат ключей/значений `MxDeletedMsgIdsByAccount` и лимит 1000 сохранены.
- Добавлен тест `tests/test_optimization_stage5a_deleted_ids_cache.py`.
- Тесты: `Ran 218 tests in 0.609s — OK (skipped=1)`.
- **Codemagic build:** build `6b3662a4ceca346a1b8b115d` (коммит `c6c2ab5`) — `finished`, все шаги `success`, артефакт `mxgram_57_artifacts.zip` (1 194 120 B). Компиляция подтверждена.
- Откат: `git revert <commit Stage 5a>`.

## Stage 5b — P0-1b I/O-очередь, generation counters, flush (выполнено)

- Изменены:
  - `Sources/tgapi/TLParser.swift`: `mxIOQueue` (serial, utility), `mxIOLock`, `mxIOPending`/`mxIOGeneration`/`mxIOWrittenGeneration`/`mxIOWorkerActive`, `MxPendingJSONWrite`, `mxWriteJSONNow`, `mxScheduleJSONSave` (коалесцинг, generation guard), `mxScheduleIOBlock`, `mxDrainIOWrites`, `@objc flushPendingWrites`; `mxSaveJSON` оставлен как синхронная обёртка для одноразовых миграций (`mxLoadJSON`, загрузка `_deletedLogCache`);
  - все `mxSaveJSON` внутри barrier-блоков `deletedQueue`/`editQueue`/`peerNameQueue` заменены на `mxScheduleJSONSave` (снимки COW);
  - `writeEditHistoryLocked`: формирование `out/outDates` под барьером, `UserDefaults.set` — на `mxIOQueue` с коалесцингом (`_editHistoryPersistPending`/`_editHistoryPersistInFlight`);
  - `toggleSkipPeerForDeleted`: `UserDefaults.set` вынесен на `mxIOQueue`;
  - `clearPhotoPreviews`/`clearAccountMapping`: удаление файлов `photo_previews` вынесено в `mxScheduleIOBlock` (после drain JSON-записей);
  - `Sources/tgapi/Hooks.xm`: наблюдатель `UIApplicationDidEnterBackgroundNotification` → `[TLParser flushPendingWrites]`;
  - `Sources/tgapi/Headers.h`: объявлен `+ (void)flushPendingWrites`.
- Добавлен тест `tests/test_optimization_stage5b_io_queue.py` (включая статическую проверку отсутствия синхронного I/O в barrier-блоках и модель generation counters).
- Тесты: `Ran 222 tests in 0.726s — OK (skipped=1)`.
- **Codemagic build:** build `6b36641638c27cd326481350` (коммит `0c4e8df`) — `finished`, все шаги `success`, артефакт `mxgram_58_artifacts.zip` (1 199 351 B). Компиляция подтверждена.
- Откат: `git revert <commit Stage 5b>`.

## Stage 5c — P1-4 / P1-3(partial): Postbox-кэш и копирование превью вне барьера (код готов, ожидает сборки)

- Изменён `Sources/tgapi/TLParser.swift`:
  - `_postboxMediaDirsCache: [Int64: [URL]]` под `accountMapQueue`; `clearPostboxMediaDirsCacheLocked()` вызывается при создании/обновлении mapping (`registerAccountContext`) и при `clearAccountMapping`; `postboxMediaDirs(forAccountId:forceRefresh:)` — кэш + ленивый повторный скан;
  - `persistPhotoPreviewFromPostbox` разделён на `persist…` (кэш + retry с `forceRefresh: true`) и `copyPhotoPreviewFromPostbox` (тот же лимит 8 МБ, без ресайза/ухудшения качества);
  - `recordDeletedLogEntry`: ref читается через короткий `deletedQueue.sync`, файл копируется **до** барьера (`precomputedPreview`), в барьере — только удаление из `pendingPhotoRefs`/`pendingPhotoPreviews` и вставка записи; для редкой гонки — отложенный `deferredPreviewRef` с добором превью после барьера и повторным коротким барьером для привязки `photoPreview`;
  - чтение `photoPreviewsKey` вынесено из барьера в локальную константу.
- Добавлен тест `tests/test_optimization_stage5c_postbox_cache.py`.
- Тесты: `Ran 227 tests in 0.638s — OK (skipped=1)`.
- **Codemagic build:** build `6b3665aeac3255a873435387` (коммит `42d2d5f`) — `finished`, все шаги `success`, артефакт `mxgram_59_artifacts.zip` (1 201 816 B). Компиляция подтверждена.
- Откат: `git revert <commit Stage 5c>`.

## Итог итерации (Stage 0–5c)

- Все запланированные на итерацию этапы выполнены и собраны в Codemagic: `86fdc3b` (Stage 0–3), `83526f0` (Stage 4), `c6c2ab5` (Stage 5a), `0c4e8df` (Stage 5b), `42d2d5f` (Stage 5c).
- Python-тесты: `Ran 227 tests in 0.638s — OK (skipped=1)`.
- **Остановка для проверки результатов** (по требованию). Следующие этапы: Stage 6a/6b, 7, 8, 9; Stage 10 (P0-5) и Stage 7e (бэкап) — только после согласования.

## Stage 4 follow-up — weak item в кэше узла (выполнено)

- **Причина:** кэш `msgId`/`peerKey` по `ObjectIdentifier` мог дать ложное попадание при переиспользовании адреса освобождённого `item`.
- **Исправление:** `MxNodeCacheEntry` хранит `weak var item: AnyObject?`; сравнение `entry.item === item`; `referenceObject` вместо `referenceIdentity`.
- Коммит `62e756d`; тест `tests/test_optimization_stage4_msgid_cache.py` обновлён.
- Тесты: `Ran 232 tests — OK (skipped=1)`.

## Stage 6 — сетевой парсинг (код готов, ожидает сборки)

- **6a (P1-17):** `MxFeatureFlags` + `featureFlagsLock` (`NSLock`), `refreshFeatureFlags()` (вызывается из `Hooks.mxRefreshHooksPrefs` и на `DidBecomeActive`), `featureFlags()`, `isAntiRevokeOrAutoDeleteEnabled`, `isStripForwardsEnabled`; на снимок переведены `isAntiEditEnabled`, `isSensitiveContentEnabled`, `isBlockedChatsEnabled`, `isProfileLogEnabled`, `isOwnIdKnown`, `stripTTLMedia`, `stripNoForwards`, `stripNoForwardsFromFullChat`, `applyTTLIndicator`, `stripTTLMessage`, `neutralizeDeletions`, `stripAntiSelfDestruct`, `cacheSnapshotIfNeeded`, `cacheSnapshots`, `trackVersions`, `recordShortFormOriginal`, ветки `updateShortMessage`/`updateShortChatMessage`.
- **6b (P1-1):** `stripAntiSelfDestruct` получил `parsedFlag`; `handleResponse:functionID:didParse:` и `stripAntiSelfDestruct:didParse:`; `MTRequest`-обёртка вызывает `neutralizePayload` только при `!didParse && !parsed`; `MTProto.parseMessage:` декомпрессит gzip один раз, сначала parsed-путь, raw `neutralizePayload` — только если парсер не обработал payload.
- Изменены `Sources/tgapi/TLParser.swift`, `Sources/tgapi/Hooks.xm`, `Sources/tgapi/Headers.h`; добавлен тест `tests/test_optimization_stage6_parsing.py`; обновлён `tests/test_optimization_stage1_ttl_indicator.py`.
- Тесты: `Ran 232 tests in 0.632s — OK (skipped=1)`.
- Компиляция: **не выполнена** — Codemagic API вернул `BILLING_NOT_ENABLED` при попытке запуска сборки (сборка не создана, минуты не расходовались). Требуется повторить после восстановления биллинга.
- Откат: `git revert <commit Stage 6>`.

## Stage 7 — хранилище и уведомления (7a–7d; код готов, сборка недоступна)

- **7a (P1-18):** NSE-маркер удаления импортируется при `MxAntiRevoke || MxAntiAutoDelete`.
- **7b (P1-15):** `deletedIdsKeyMessageId(_:)` — разбор числового id из ключа без `split`/аллокаций; семантика вытеснения (наименьший id) сохранена.
- **7c (P1-5):** `mxSharedAppGroupDefaults` кэширует экземпляр `NSUserDefaults` (по group, под `@synchronized`) вместо создания на каждый вызов.
- **7d (P1-7):** `edit_history.json` (`versions`/`dates`) с приоритетным чтением, fallback на старые ключи `UserDefaults` и миграцию 1.4.3; запись — на `mxIOQueue` с коалесцингом; **dual-write** в старые ключи `MxEditHistoryByPeer`/даты для безпотерьного отката на предыдущую сборку.
- Stage 7e (бэкап) не реализовывался — требует согласования.
- Изменены `Sources/tgapi/TLParser.swift`, `Sources/tgapi/SideloadAppGroupFix.xm`; добавлен тест `tests/test_optimization_stage7_storage.py`.
- Тесты: `Ran 237 tests in 0.635s — OK (skipped=1)`.
- Компиляция: **не выполнена** (`BILLING_NOT_ENABLED`).
- Откат: `git revert <commit Stage 7>`.

## Stage 8 — UI и UI-хуки (выполнено; сборка недоступна)

- **8a (P1-8):** `mxNodeFlagsForClass` — atomic last-class cache (`sMxLastNodeClass`/`sMxLastNodeFlags`) перед `os_unfair_lock`/`CFDictionary`.
- **8b (P1-9):** `mxUpdateChatDeletedPill` — кэш `(account, peer, enabled, count)` в associated object контроллера; `viewDidLayoutSubviews` (`refresh == NO`) не читает журнал при неизменном состоянии; кэш обновляется на всех путях и при `refresh == YES`.
- **8c (P1-16):** `activeMessageNodesById` (`NSMapTable strongToWeakObjectsMapTable`) — индекс `msgId → weak node`; `handleMessagesChanged` для удалений берёт только нужные узлы (полный обход оставлен для `becomeActive`).
- **8d (P1-12):** `loadPersistedIds` прогревает `_peerNames`/`peerAvatars` на `peerNameQueue` (не на main).
- **8g (P1-14):** `ChatControllerImpl`: `mxEnsureChatObservers`/`mxRemoveChatObservers` (идемпотентно), подписка в `viewDidLoad`/`viewWillAppear`, отписка в `viewWillDisappear`/`dealloc`.
- Не реализованы в этой итерации: 8e (асинхронный thumbnail), 8f (ленивый журнал/кэш дат), 8h (`INPreferences`) — требуют сборки/проверки на устройстве и отдельного решения по поведению Siri.
- Коммит `ec6f6b8`; тест `tests/test_optimization_stage8_ui.py`; общий прогон `Ran 251 tests — OK (skipped=1)`.
- Компиляция: **не выполнена** (`BILLING_NOT_ENABLED`).

## Stage 9 — дополнительные P2-исправления (выполнено; сборка недоступна)

- **9a (P2-1):** добавлен хук `NSNotificationCenter postNotificationName:object:` (2-аргументный) для anti-screenshot.
- **9b (P2-2):** `ASControlNode sendActionsForControlEvents:withEvent:` — `sMxConfirmCalls` проверяется до чтения `accessibilityLabel`.
- **9c (P2-3):** `_mxGestureAttached` → `atomic_bool sMxGestureAttached`; чтение/запись атомарные.
- **9d (P2-4):** `MxDownloadBoost +install` — скан классов на глобальной очереди, swizzle/наблюдатель на main.
- **9f (P2-6):** `mxContextForService` кэширует `Ivar` (dispatch_once), вычисляется лениво только для нужных function ID в `addRequest:`.
- **9l (P2-12):** маска `flags` больше не применяется к `flags2` (в `stripNoForwards` и `stripTTLMessage`).
- **9m (P2-13):** интерполяция строк в `diag(...)` на горячем пути обёрнута в `if diagEnabled`.
- **9o (P2-15, частично):** `GhostExceptions.m` — `sEntries.count` для лога читается под локом; `sharedContext`/`warnedUnresolvedOwnId` не менялись (низкий риск, отложено).
- **9p (P2-16):** `Mx.m fetchAnnouncement` — кэш ответа на 1 час в памяти.
- Не реализованы: 9e, 9g (уже покрыты Stage 7/гейтинг), 9h, 9i, 9j, 9k (спойлеры — согласование), 9n (мёртвый код — согласование), 9q/9r (продуктовые решения).
- Изменены `Hooks.xm`, `UIHooks.xm`, `TLParser.swift`, `MxDownloadBoost.m`, `GhostExceptions.m`, `Mx.m`; добавлен тест `tests/test_optimization_stage9_p2.py`.
- Тесты: `Ran 251 tests in 0.668s — OK (skipped=1)`.
- Компиляция: **не выполнена** (`BILLING_NOT_ENABLED`).
- Откат: `git revert <commit Stage 8>` / `<commit Stage 9>`.

## Финальная проверка и отчёт (выполнено)

- Повторно проверены Stage 1–5c: найдена и исправлена регрессия Stage 4 (ObjectIdentifier reuse) — коммит `62e756d`.
- Реализованы Stage 6, 7 (7a–7d, без 7e), 8 (8a–8d, 8g), 9 (выборочно безопасные P2).
- Финальный прогон Python-тестов: `Ran 251 tests in 0.668s — OK (skipped=1)`.
- **Codemagic (новый аккаунт/приложение `6b366db7d34d15045f4e68de`):**
  - build `6b366dd90270e74c4687d383` (коммит `6ce8f9f`) — **failed** на шаге `Build Mx.dylib`: `UIHooks.xm:3565/3570/3581/3592: no known instance method for selector 'mxEnsureChatObservers' / 'mxRemoveChatObservers'` (Logos `%new`-методы не видны компилятору в точках вызова). Остальные файлы (включая `TLParser.swift`, `Hooks.xm`, `MxDownloadBoost.m`, `Mx.m`, `GhostExceptions.m`) скомпилировались.
  - Исправление: объявление `@interface UIViewController (MxChatObserversPrivate)` с селекторами перед `%hook ChatControllerImpl` — коммит `ba1430a`.
  - Повторная сборка `6b366f9359f7fdeb3203ebc7` (коммит `ba1430a`) — **finished**, все шаги `success`, артефакт `mxgram_2_artifacts.zip` (1 204 307 B). **Компиляция Stage 6–9 подтверждена.**
- Создан `FINAL_REPORT.md`; ветка отправлена в `origin/optimization/deepseek`.
- Stage 10 (P0-5) и Stage 7e (бэкап) не реализованы — требуют согласования.

## Непроведённые проверки (накопленно)

- Компиляция Swift/ObjC (Theos/Codemagic) — не выполнялась (нет тулчейна на Windows).
- Нативные ObjC-тесты (`tests/*.m`) — не выполнялись (требуют macOS).
- Instruments / физический iPhone — не выполнялись.
- Python-тесты проверяют статические инварианты/логику-модели, но не доказывают корректность нативного Swift/ObjC.

## Требует проверки на iPhone (после сборки)

- Stage 1: отсутствие лишней пересборки ответов (Instruments), корректность TTL-маркера.
- Stage 2: Main Thread Checker при редактировании, обновление бейджа.
- Stage 3: TTL-медиа под нагрузкой, multi-account logout/remove.
- Stage 4: Time Profiler прокрутки/открытия чата, бейджи/маркеры/подсветка из журнала.
- Stage 5a/5b: отсутствие блокировки main при удалениях, kill-тест (JSON валиден), File Activity, flush при уходе в фон; миграция/чтение `MxDeletedMsgIdsByAccount`.
- Stage 5c: превью фото после удаления (Postbox lookup), смена/удаление аккаунта (инвалидация кэша каталогов), отсутствие фризов.
