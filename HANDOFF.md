# HANDOFF — client complaints 28/11–1/12 (2026-12-01, branch fix/client-20261119)

Base 3be2e63 (1.0.81+2089). Committed here, NOT pushed, NOT built, NOT deployed. pubspec version not bumped.

## Done
- 8c17429 + 512b167 voice note while on a mic: capture really released (LiveKit sender detached), mesh gives up call mode when muted/listening, detection moved to `lib/services/mic_share.dart`. Needs real phones.
- 970146a CP heart + room name move continuously (cached bitmaps, ~30 fps `widgets/ambient_clock.dart`).
- 3832639 other user's profile shows their frame.
- d1ec9da repaint boundaries, speaking ring/home pulse at ~30 fps, covered decor videos pause. Not measured.
- d708bb5 effects: "remove animations" phones, decoder leak, timeouts, still-picture fallback, `fx` logging.
- 48558ba tests for lucky counter, admin own agency, graded frames (no behaviour change; lucky economics untouched).

## Review (Opus 5.5, 2026-12-01) — done
- Production engine: LiveKit for all rooms (memory: voice_engine=livekit since 2026-09-29; not re-checked on the server). Mesh is fallback only.
- Fixed: 9a5bd0e mesh leaveVoice now unwatches mic share (a yield active at leave refused every unmute in the next room; after a LiveKit room the mesh watch was never re-armed); both engines serialise `_syncVoiceMode`; LiveKit noise-suppression toggle no longer restarts the capture while another app records.
- Fixed: f55862a deduplicated entrance clip stalled the queue behind it.
- Fixed: cb7bc6f SVG gift WebView failing asynchronously left an empty view (now shows the icon) + test.
- Checked, OK: Kotlin by reading (imports, `clientAudioSource`/`clientAudioSessionId` API 24 under the N guard, `isClientSilenced` behind SDK 29, trailing comma OK on Kotlin 2.1, MediaRecorder import removal safe); LiveKit `replaceTrack(null)` + `unmute` → `restartTrack` puts a fresh track back on the sender; video gift stale-attempt guards (no decoder leak), still fallback, single onComplete; covered videos resume via TickerMode; CP heart sprites bounded (trim > 11), no per-frame growth; lucky economics untouched (backend change = one test only).
- Tests after review: flutter 238 pass / 7 fail (the same 7 pre-existing layout tests); analyze 0 errors; backend tsc OK, luckyBatchThrows passes.
- Verdict: OK to build via CI (tag), NOT OK to ship before the device tests below pass.
- Known, not changed (needs devices): any always-on recorder that Android reports with a non-VOICE_COMMUNICATION source (e.g. an OEM voice-wake service) would make the speaker yield and stay silent while the UI shows unmuted. Same rule shipped since 1.0.78 without reports; breadcrumbs `recordings mode=…` show it. Android ≤ 9 cannot detect WhatsApp at all (its start fails before a config is reported).

## Remaining
- CI build (first compile check of the Kotlin change in MainActivity.kt), bump version, device tests: voice note (muted / unmuted / listener, then room hears you again); Samsung with "Remove animations" ON + 10 video gifts in a row; CPU in an empty room before/after.
- Heat/heaviness: looping decor videos still decode; measure, then shrink existing decor files server-side.
- Store listing (not touched): needs title/descriptions AR+EN, 512x512 icon with square corners (logo.png has black rounded corners), 1024x500 feature graphic (none in repo), new screenshots. `app/web` still says samafox with the default Flutter icon; `docs/aso-plan.md` has the old name.
- Pre-existing failing tests (layout/golden, unrelated): fruit_wheel x3, greedy_cat_layout x1, seats_grid_layout x3.
- Local flutter: the shared pub cache is corrupt (app_links_web-1.0.4); use a private PUB_CACHE.

---

# HANDOFF — agency wallet + branch approval (2026-10-29)

Branch `feat/agency-wallet-20261029`, base 3d7c650 (= what prod runs). Backend only in this worktree.
The app lives on `feat/i18n-2026-10-23` (main checkout) — separate task.

## Client request (Arabic, verbatim intent)
1. Charging agency has its OWN wallet ("رصيد وكالة الشحن خاص بالوكاله فقط"). Selling/charging users comes out of it,
   never out of the personal wallet, so an agent who plays/gifts can't burn his trade stock by mistake.
2. Agent moves coins agency → personal ("هشحن علي محفظتي مليون من وكالتي") to play/gift. ONE-WAY only.
3. Admin dashboard: freeze ALL charging-agency wallets, or freeze one agency by ID.
4. When an owner charges one of his branches he chooses: «إضافة كوينزات وكالة شحن» (branch's agency wallet)
   or «إضافة كوينزات محفظة شخصية» (branch's personal wallet).
4b. (22:40 update) The choice applies to ANY recipient who is a charging agent (OWNER or BRANCH seat of an approved
   CHARGING agency), not only own branches: «شحن وكالة شحن» → their agency wallet, «شحن حساب شخصي» → personal.
   Recipient not a charging agent → personal only (no choice shown; server ignores wallet:'agency').
4c. (22:48 FINAL, client: «الاسهل معاك اعمله») NO choice in the app: a charge to a charging agent goes AUTOMATICALLY
   to his agency wallet; he moves it to personal himself (withdraw). Anyone else → personal wallet. Server ignores `wallet`.
5. Adding a branch (HOSTING and CHARGING) needs the user's قبول/رفض — no branch without consent.

## Owner decisions (2026-10-29)
- Agency wallet starts at 0 for everyone. Personal balances are NOT touched. Admin top-ups go to the agency wallet from now on.
- Each BRANCH has its own agency wallet (not shared with the owner).
- Branch approval ships in the same update.

## Design
- Wallet lives on the seat: `AgencyMember.agencyWalletCoins BigInt @default(0)` (OWNER seat = agency wallet,
  BRANCH seat = that branch's wallet). Do NOT reuse `ChargingAgency.balanceCoins` (holds stale pre-2026-08 values).
- Freeze: `ChargingAgency.walletFrozen Boolean @default(false)` + a global flag in app_settings
  (key `charging_wallets_frozen`, follow how other app_settings flags are read/cached).
  Frozen ⇒ no sale/charge, no agency→personal withdraw, no owner→branch move. Admin top-up still allowed.
  Message: «رصيد الوكالة مجمّد من الإدارة».
- Insufficient agency wallet: 409 «رصيد الوكالة غير كافٍ — المتاح N كوينز».
- Every debit/credit: atomic (`updateMany` with `gte` guard, like the current personal debit) inside one tx,
  plus the existing ledger/transaction rows pattern so the admin can audit.
- Invite for a branch: `AgencyInvite.role String @default("MEMBER")` ('MEMBER' | 'BRANCH'). Accept on a BRANCH invite
  creates/upgrades the BRANCH seat (one-agency rule, MAX_BRANCHES, AgencyBranch row where the charging path needs it).
- Migration: one additive SQL file `backend/prisma/migrations/20261029120000_agency_wallet/migration.sql`
  (prod applies by hand — no data rewrites, defaults only).

## Tasks
- [x] A backend wallet + freeze + withdraw + admin endpoints + tests (883cb2c)
- [x] B backend branch invites (accept/reject) + 4c automatic routing (WIP commit)
- [x] branchConsent test type fix (465/465 pass)
- [ ] C admin-dashboard.html: wallet column, top-up into agency wallet, freeze one / freeze all
- [ ] D app (feat/i18n branch): show both balances, withdraw button, branch-charge wallet choice, branch invite accept/reject, show server error messages
