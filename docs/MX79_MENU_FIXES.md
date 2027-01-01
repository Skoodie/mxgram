# MX79 menu fixes

Base: `fix/mx79-audit` at `9280c57`. Implements `AUDIT_MX79_MENU_REPORT.md`
without changing release metadata or publishing a Feather release.

| Commit group | IDs | Result |
| --- | --- | --- |
| Account isolation | MNU-01, MNU-02, MNU-03, MNU-04, MNU-10 | Ghost uses an owned snapshot and explicit mutation owner; rename/pickers/media activity invalidate on account replacement; peers and metadata use the configured account; legacy tracking migrates once and missing accounts stay off; profile actions share the per-account screen. |
| Settings and UI lifetime | MNU-05, MNU-06, MNU-07, MNU-08, MNU-09, MNU-11, MNU-16 | Map row visible; typed banner backup/reset; imported media OFF cleans local files; token-owned preview lasts three seconds and cancels on exit; owned modals apply live capture policy; one effective-language resolver; announcements validate record and field types. |
| Accessibility and text | MNU-12, MNU-13, MNU-14, MNU-15, MNU-17, MNU-18 | Complete log modules; expanded edit speaks Before/After; Ghost shows account and legacy-list explanation; reset names preserved rules/retention/language and deleted media; map and safe-mode text corrected. |

Normal settings backup still excludes account/chat rules, exceptions, journal data,
coordinates and device-specific background-cache consent. `MxProfileChangesLog`
remains a compatibility aggregate derived from the account map, not an independent
UI switch. Importing that legacy flag cannot override an established account map.
Banner style accepts 0/1; duration accepts 0 (until dismissed) or finite 1..30 seconds.

Validation is host-only: Python source/model regressions and `git diff --check`.
It does not establish Objective-C/Swift compilation or UIKit runtime behavior.
Before shipping, build `Mx.dylib` with the existing Theos/Codemagic toolchain and
check on iPhone:

- A/B switching with Ghost rename, profile/chat picker, rule draft and media share open;
- migration from legacy tracking and Ghost lists, fresh B staying off, scoped avatars;
- all nested modals, alerts and action sheets in screenshots/recording, including
  failure rollback of the private secure-canvas operation;
- rapid Card/Island preview replacement, leaving the page and arrival of a real banner;
- backup/reset/import-OFF cleanup using disposable media, first-run RU -> EN;
- VoiceOver Before/After, large text, keyboard, narrow screens, light/dark themes.

No iOS build, simulator/device run, screenshots or Instruments results are claimed.
