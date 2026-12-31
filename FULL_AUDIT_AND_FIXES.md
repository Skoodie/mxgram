# MXGram — полный аудит и исправления (mx72)

**Ветка:** `test/mx72-full-audit`
**База:** `3414c50` (`test/mx71-cold-delete-trace`, trace3)
**Итоговый код:** `ba0bbc2` (документация добавляется отдельным docs-коммитом)
**Статус:** тестовая сборка собрана и проверена компилятором; на iPhone не проверялась.
**Публикация:** Feather / `main` / `repo.json` не изменялись.

---

## 1. Короткие ответы

- **Найдены ли ошибки?** Да. Подтверждены и исправлены ошибки изоляции аккаунтов, персистентности Anti-Delete/Anti-Edit, TL-масок, гонок в policy/UI-хуках, обработки pending read, Video-to-Voice, FilePickerFix, LocationHook, App Group sync и UI-reuse/темы/доступности.
- **Что исправлено?** См. раздел 3. Все исправления внесены в `Mx.dylib`-исходники и покрыты статическими/модельными regression-тестами.
- **Anti-Delete при закрытом Swiftgram?** Устранена подтверждённая причина ложного `KnownAccounts=2`: `mxReloadCacheLocked` больше не возвращает `sCachedAccounts` в `sKnownAccounts`; logout удаляет только известный аккаунт, сохраняя его правило. Неоднозначное владение по-прежнему честно отклоняется, а не приписывается активному аккаунту. **На реальном iPhone cold-start сценарий после этого фикса не перепроверялся.**
- **Проверено ли на iPhone?** Нет. Физического iPhone/симулятора в среде нет. Проверены Python-набор, Swift-resolver на macOS (Codemagic) и полная Theos-сборка.
- **Производительность?** Убраны лишние аллокации/сканирования на горячих путях: кеш Ivar по классу, `dispatch_once` для DownloadBoost, thread-local пара для node-флагов, полный обход живых узлов без единичного индекса, generation-guard для записи deleted IDs, проверка `responseParser` до вызова, отложенный reload UI после switch-анимаций.
- **Готовность?** Готово как тестовая сборка для iPhone-прогона. Не готово к публикации в Feather до проверки closed-app Anti-Delete и UI на устройстве.

---

## 2. Таблица функций

| Функция | Статус после аудита | Комментарий |
| --- | --- | --- |
| Ghost Mode (online/typing/read/stories/actions) | Исправлено, нужен iPhone | Исключения проверяются только при `hideRead`; screenshot notification возвращает корректный fake updates response. |
| Read on Reply | Исправлено | Pending read привязан к `MTContext`/service, а не к глобальному fallback. |
| Keep Voice Unplayed | Без изменений логики | Покрыто существующими тестами; проверка на iPhone в общем плане. |
| Anti-Delete (открытое приложение) | Исправлено | Generation-guard записи deleted IDs, безопасное слияние при загрузке, очистка логов с UI-уведомлением. |
| Anti-Delete (фон / закрытое приложение) | Исправлена причина cold-start; нужен iPhone | `KnownAccounts` больше не раздувается из сохранённых правил; при двух реально известных аккаунтах неоднозначность отклоняется. |
| Anti-Edit (включая A → B → A) | Исправлено | Defaults считаются более новым источником при расхождении с JSON; stale-файл перезаписывается. |
| Profile Change Log | Исправлено | Per-account режим по умолчанию OFF; ответы другого `MTContext` не пишут имена/аватары/профиль в активный аккаунт; reset очищает карты профиля. |
| Message Protection | Исправлено | Оценка правила выполняется под `sPolicyLock`; known accounts отделены от сохранённых правил. |
| Background Notification Cache (NSE) | Без регрессий | Импорт и проверки аккаунта сохранены; stale-ключи App Group теперь удаляются при sync. |
| Fake Location | Исправлено | Флаг не сбрасывается гонкой с сохранением координаты; фейковый `CLLocation` с валидной accuracy/timestamp. |
| Video-to-Voice | Исправлено | Таймаут отменяет `PHImageRequestID`, `CMTime` проверяется на valid/numeric, временные каталоги чистятся при ошибке/таймауте и по возрасту. |
| Download Boost | Исправлено | Убран fallback по числу аргументов, строгая проверка ABI, защита от повторного swizzle. |
| FilePickerFix | Исправлено | Хуки ставятся сразу, gate на каждый вызов; оригинал пользователя не перемещается; уникальные имена при дубликатах. |
| SideloadAppGroupFix | Исправлено | При sync удаляются stale-ключи, которых больше нет в standard defaults. |
| Ads / Content / Screenshot bypass | Исправлено частично | Screenshot notification response исправлен; остальное — существующая логика, проверка на iPhone. |
| Debug Logger / Compatibility | Исправлено | `hasErr` по `lastErrorMs`; reload после switch не синхронный. |
| UI / Design System | Исправлено частично | Reuse ячеек, accessory constraints, chevron expanded, тема sheet/селекторов, accessibility labels/value; часть P3-полировки остаётся. |
| Settings export/import/reset | Исправлено частично | Reset очищает профильные карты и перезагружает protection cache; protection policy намеренно не входит в export/import/reset (privacy-инвариант). Импорт сохраняет частичное применение валидных полей с подсчётом rejected. |

---

## 3. Что исправлено

### 3.1. Коммит `51b8043` — изоляция аккаунтов, персистентность, TL-маски

- `Sources/tgapi/MxProtectionPolicy.m`
  - `mxReloadCacheLocked`: `sCachedAccounts` больше не возвращаются в `sKnownAccounts`; известные аккаунты восстанавливаются только из `kMxKnownAccountsKey`.
  - `MxProtectionRegisterKnownAccountId` / `MxProtectionRemoveKnownAccountId`: синхронизация в App Group при изменении списка.
- `Sources/tgapi/TLParser.swift`
  - `scheduleDeletedIdsPersist` / `loadPersistedIds`: добавлены `_deletedIdsGeneration`, `_deletedIdsPersistWrittenGeneration`, generation-guard и слияние снимка под barrier — поздняя старая запись не перетирает новую.
  - `mxLoadJSON`: миграция из defaults удаляет ключ только после успешной записи и проверки чтения.
  - `loadEditHistory`: при расхождении defaults/JSON выбираются defaults (rollback build), файл перезаписывается.
  - `stripNoForwards` / `stripTTLMessage` / `stripTTLMedia` / `stripNoForwardsFromFullChat`: точечные маски (flags.27 у channel, flags.26/25/2 у message/media), сохранение `altDocuments`/`videoCover`/`videoTimestamp`, независимость noforwards и TTL.
  - `isSelfDestructingMessageId`: per-account и per-peer хранение; unknown-account ids переносятся при подтверждении аккаунта.
  - `clearDeletedMessagesLog` уведомляет UI после изменения под barrier.
- Тесты: `tests/test_mx72_full_audit.py` (account cleanup, deleted ids, migration, edit history, TL masks).

### 3.2. Коммит `e2dc906` — хуки, pending reads, UI-узлы, Download Boost

- `Sources/tgapi/Hooks.xm`
  - `mxContextForService`: кеш Ivar по классу под `os_unfair_lock`, без общего `ctxIvar`.
  - `UIApplicationDidEnterBackground`: flush вынесен в background task; `responseParser` проверяется перед вызовом.
- `Sources/tgapi/FunctionHandler.m`
  - Pending read fallback привязан к `service`, а не к глобальному `mxFallbackContext`; `mxPeekPendingRead` принимает `service`.
- `Sources/tgapi/UI/MxDownloadBoost.m`
  - `dispatch_once` для install, проверка `method_getNumberOfArguments == 10`, защита от повторного swizzle.
- `Sources/tgapi/UI/UIHooks.xm`
  - Thread-local fast path заменён на `static __thread` пару; удалён единичный индекс `activeMessageNodesById`, обновление идёт по всем живым узлам; pill cache учитывает `showPill` и существование pill.

### 3.3. Коммит `0e0baf6` — обновление инвариантов и regression-тесты

- Обновлены устаревшие проверки в `test_ghost_panel.py`, `test_journal_storage.py`, `test_mx46_chat_ui_and_peer.py`, `test_optimization_stage3_selfdestruct.py`, `test_optimization_stage5a_deleted_ids_cache.py`, `test_optimization_stage8_ui.py`, `test_optimization_stage9_p2.py`.
- Добавлен `tests/test_mx72_full_audit.py`.

### 3.4. Коммит `df1166b` — account gate ответов, TTL/noforwards, media, UI

- **Изоляция фоновых ответов другого аккаунта**
  - `TLParser.swift`: `findActiveNetworkContext` / `pushResponseAccountGate` / `popResponseAccountGate` / `responseAccountContextAllowed`.
  - `noteUsersAnywhere` пропускает запись имён/аватаров/профиля, если `MTContext` ответа не совпадает с `MTContext` активного `AccountContext`.
  - `Hooks.xm`: `MTRequestMessageService -addRequest:` ассоциирует `MTContext` с `MTRequest`; `MTRequest -setPayload:...` передаёт его в `handleResponse`; `MTProto -parseMessage:` передаёт `context` в `stripAntiSelfDestruct`.
  - `Headers.h`: новые ObjC-селекторы с `networkContext:`; старые селекторы сохранены.
- **TL-гейты**
  - `isStripForwardsEnabled` больше не включает `antiSelfDestruct`; `stripNoForwards` и `stripTTLMessage` разделяют `disableForwardRestriction` и `antiSelfDestruct`.
  - Short-form обработчики `updateShortMessage` / `updateShortChatMessage` / `updateShortSentMessage` проверяют `antiSelfDestruct` и учитывают peer.
- **Protection policy**
  - `MxProtectionShouldProtectDelete` / `MxProtectionShouldProtectEdit` вычисляют правило под `sPolicyLock`.
- **Settings / reset**
  - `MxSettingsHelpers.m`: reset очищает `MxProfileChangesLog`, `MxProfileChangesMode`, `MxProfileChangesModeByAccount`, `MxProfileChangesSelectedUsersByAccount`.
  - `Mx.m`: после reset/import вызываются `MxProtectionReloadCache()` и `mxSyncSettingsToSharedGroup()`.
- **Media / hooks**
  - `VideoToVoice.xm`: NSLock вместо `__block atomic_bool`, отмена `PHImageRequestID`, проверка `CMTIME_IS_VALID/NUMERIC`, очистка временных каталогов (`mxRemoveVoiceOutput`, `mxCleanupStaleVoiceDirs`).
  - `FilePickerFix.xm`: хуки ставятся безусловно (per-call gate), fallback `moveItemAtURL` удалён, уникальные имена при дубликатах.
  - `LocationHook.xm`: повторная проверка координаты через `mxSyncFakeLocationFlagWithSavedCoordinate`; фейковый `CLLocation` с accuracy/timestamp.
  - `SideloadAppGroupFix.xm`: удаление stale-ключей при sync.
  - `FunctionHandler.m`: Ghost exception проверяется только при `hideRead`; screenshot notification возвращает `fakeUpdatesResponse`.
- **UI**
  - `MxDesignSystem.m`: `prepareForReuse` сбрасывает `accessoryType`; toggle получает accessibility label/hint.
  - `MxGhostPanel.inc`: активные toggle/link constraints переключаются без конфликта; `prepareForReuse`; counter/accessibility очищаются.
  - `MxDebugLogViewController.m`: `hasErr` по `lastErrorMs`; reload после switch отложен.
  - `MxMessageProtectionViewController.m` и `Mx.m`: тема применяется через `mxApplyClientThemeToViewController`.
  - `Mx.m`: chevron expanded соответствует состоянию секций; профильный контекст-меню не показывает удаление для вкладки Profiles; custom stars reset вызывает `markPendingChanges`.
  - `MxJournalCard.inc` / `MxMenu.inc` / `UIHooks.xm`: accessibility labels/value, баннер, ghost/info buttons, удалённые кнопки.
  - `LanguageSelector.m` / `LocationSelector.m`: размер/доступность close button, autoresizing map.
- **Тесты**
  - `tests/test_mx72_full_audit.py`: добавлены проверки foreign account gate, noforwards/TTL, reset/profile, policy lock, Video-to-Voice cleanup, UI reuse/theme.
  - `tests/test_optimization_stage6_parsing.py`: обновлены ожидания под `networkContext:`.

### 3.5. Коммит `ba0bbc2` — исправление сборки

- `Hooks.xm`: `MTProto` receiver приводится к `id` перед `respondsToSelector:` (Logos forward declaration).
- `LanguageSelector.m` / `LocationSelector.m`: `MxTxt` заменён на `[MxLocalization localizedStringForKey:@"CLOSE"] ?: @"Close"` (макрос существует только внутри `Mx.m`).

---

## 4. Проверка

- **Python:** `python -B -m unittest discover -s tests -p "test_*.py" -v` — `Ran 283 tests — OK (skipped=1)`.
- **`git diff --check`:** чисто.
- **Swift resolver на macOS:** Codemagic step `Verify Swift deletion owner resolution` — `success`.
- **Codemagic `build-mx-dylib`:**
  - Первая сборка `6b369469f3938a93b1442902` (`df1166b`) — `failed`: `MxTxt` вне `Mx.m` и forward declaration `MTProto`; исправлено в `ba0bbc2`.
  - Итоговая сборка `6b3695bf1b386e1879e2a745` (`ba0bbc2cfd9f0d201515a6fe622af66ea779b1db`) — `finished`, все шаги `success`.
- **Артефакт:** `mxgram_10_artifacts.zip` (1 243 439 B), внутри `packages/Mx.dylib` (3 546 992 B), SHA-256 `c716ca7bd8a079faaaac631a9bd4c74964fd5f704a64c6ed5c4807e77289ecf4`.
- **Бинарник:** Mach-O 64-bit thin, `MH_DYLIB` (filetype 6), `CPU_TYPE_ARM64` (`0x0100000c`), 43 load commands.

---

## 5. Остаточные риски и ограничения

1. **Нет iPhone-проверки.** Cold-start Anti-Delete, NSE и UI-темы/скроллинг не проверены на устройстве.
2. **Python-тесты статические/модельные.** Компилятор и Swift resolver проверены Codemagic; рантайм-поведение на iOS — нет.
3. **Ghost Exceptions** остаются глобальным списком (не per-account storage) — архитектурный риск, менять формат без iPhone-теста UI не стал.
4. **Video-to-Voice** переключатель остаётся глобальным `kVideoToVoice` (кнопка в preview меняет его же); независимое per-video состояние не вводилось.
5. **Settings import** применяет валидные ключи частично и считает rejected (это закреплено существующими тестами `test_settings_and_location.py`); atomic-import не вводился.
6. **Reset** намеренно не очищает `MxAccountProtectionPolicy` / `MxKnownAccountIds` (privacy-инвариант `test_mx50_protection_policy.py`).
7. **UI P3:** остаются мелкие улучшения — Dynamic Type для Apply-bar, часть accessibility-действий (pill activation), отдельные layout/inset детали; не блокируют сборку.
8. **NSE:** обработка opaque deletion push и холодный старт с двумя реально залогиненными аккаунтами требуют отдельного iPhone-прогона; неоднозначность намеренно не угадывается.

---

## 6. Минимальный план проверок на iPhone

1. Установить тестовый `Mx.dylib` из артефакта (без публикации в Feather).
2. **Один аккаунт, cold start:** закрыть Swiftgram, удалить сообщение с другого устройства, открыть приложение. Проверить: owner подтверждён, запись в журнале/баннере/pill, нет дублей, нет краша.
3. **Два аккаунта:** при закрытом приложении удалить сообщение без явного владельца. Ожидаемо: `ambiguous` отклоняется, запись не попадает в чужой аккаунт. Затем повторить с явным владельцем для каждого аккаунта и переключением A↔B.
4. **Открытое приложение:** Anti-Delete (журнал + in-chat), Anti-Edit A→B→A, TTL/исчезающие, noforwards, screenshot bypass, ads/18+.
5. **Profile Log:** включить режим для одного аккаунта, убедиться, что фоновый ответ второго аккаунта не пишет в профиль активного; проверить смену имени/username/фото.
6. **Video-to-Voice:** обычное видео, trim, видео без звука, отмена/таймаут, проверить очистку `tmp/MxVideoToVoice` и корректную длительность.
7. **Fake Location / FilePicker / Download Boost / Sideload App Group:** выбор точки и перезапуск; дубликаты имён файлов; boost; отсутствие stale-ключей.
8. **UI:** светлая/тёмная тема, скролл ячеек (reuse), VoiceOver на главных строках/переключателях/журнале; настройки export/import/reset.
9. При ошибке — снять санитизированный Debug Log отчёт (без текстов переписок, имён, телефонов, реальных ID, медиа и push-данных).
