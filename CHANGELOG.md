<!--
BELGE KAPSAMI

AMAÇ:
Projenin sürümler arasındaki önemli ve kullanıcı açısından anlamlı
değişikliklerini kronolojik olarak belgelemek.

DAHİL:
- Unreleased ve yayımlanmış sürümlerdeki kayda değer değişiklikler
- Added / Changed / Deprecated / Removed / Fixed / Security kategorileri
- Breaking değişiklikler ve gerektiğinde kısa upgrade etkisi
- Sürüm numarası ve yayın tarihi

DAHİL DEĞİL:
- Ham git commit geçmişi
- Her küçük refactor veya dahili bakım işi
- Gelecek planları → ROADMAP.md
- Mimari açıklamalar → ARCHITECTURE.md
- Uzun kullanım veya migration rehberleri

KURAL:
Changelog bir commit dökümü değildir. Yalnızca okuyucunun bilmesi gereken
kayda değer değişiklikleri, Keep a Changelog yapısına uygun şekilde belgeleyin.
-->

# Changelog

Bu projedeki tüm önemli değişiklikler bu dosyada belgelenir.

Biçim [Keep a Changelog](https://keepachangelog.com/en/2.0.0/) standardına
dayanır ve proje [Semantic Versioning](https://semver.org/spec/v2.0.0.html)
kullanır.

## [Unreleased]

## [v0.8.1](https://github.com/pitonmert/word-match/releases/tag/v0.8.1) - 2026-12-27

### Changed

- Offer answer reveal only on written questions.
- Count each correctly answered question type once in topic progress.
- Show pending progress on iPhone and keep topic navigation available during refresh.

## [v0.8.0](https://github.com/pitonmert/word-match/releases/tag/v0.8.0) - 2026-12-26

### Changed

- Keep each topic in one practice session, with retries before the next five words.
- Space written prompts after multiple choice and prioritize written recall within reinforcement pairs.
- Show the level and completion percentage on web and iPhone topic cards.
- Keep one home action on the iPhone completion screen.

## [v0.7.0](https://github.com/pitonmert/word-match/releases/tag/v0.7.0) - 2026-12-24

### Changed

- Start each reinforcement session with up to ten questions ordered by their due dates.
- Schedule incorrect and revealed reinforcement answers for a later session while preserving unanswered questions.
- Simplify iPhone completion actions and keep the selected topic visible after closing an unanswered session.
- Keep the iPhone app in portrait orientation.

## [v0.6.1](https://github.com/pitonmert/word-match/releases/tag/v0.6.1) - 2026-12-22

### Fixed

- Keep the last practiced topic when another topic is opened without answering a question.
- Treat unattempted sessions as new work and preserve sessions with recorded answers.

## [v0.6.0](https://github.com/pitonmert/word-match/releases/tag/v0.6.0) - 2026-12-22

### Added

- Preserve unfinished topic and reinforcement sessions independently across web and iPhone.
- Return to the last practiced topic from the iPhone topic carousel.

### Changed

- Switch topics without ending the previous session or requesting confirmation.
- Resume reinforcement from a dedicated expandable iPhone tab.
- Keep topic cards centered, with consistent spacing on smaller iPhones.
- Keep correct-answer transitions stable and refine practice labels on iPhone.
- Preserve answer synchronization and device ownership when switching sessions.

## [v0.5.2](https://github.com/pitonmert/word-match/releases/tag/v0.5.2) - 2026-12-20

### Added

- Register a Word Match account on iPhone.
- Start a dedicated review session from the home screen or after completing a topic session.

### Changed

- Complete new-word questions and their retries before offering a separate spaced review session on web and iPhone.
- Distinguish learning, review, and retry stages with consistent labels and progress colors.
- Remove numeric question progress text while retaining visual and accessible progress indicators.

## [v0.5.1](https://github.com/pitonmert/word-match/releases/tag/v0.5.1) - 2026-12-20

### Changed

- Reduce automatic advance after a correct answer from 800 ms to 300 ms on web and iPhone.
- Simplify topic cards by removing redundant status headings on iPhone.

### Fixed

- Center the current topic when opening or restoring the iPhone home screen.

## [v0.5.0](https://github.com/pitonmert/word-match/releases/tag/v0.5.0) - 2026-12-20

### Changed

- Combine up to five new or incomplete words and five due review questions in a single study session.
- Require a correct answer in both written directions for newly learned words while preserving existing progress.
- Keep the initial outcome for spaced review scheduling when an incorrect answer is repaired during a session.
- Automatically start a review session when no new topic is available.
- Simplify the iPhone home screen with equal-sized, tappable topic cards, swipe navigation and a topic picker.

## [v0.4.0](https://github.com/pitonmert/word-match/releases/tag/v0.4.0) - 2026-12-19

### Added

- Retry wrong and revealed answers at the end of web sessions until every answer is correct. Results keep the first-round answers.
- Flag web questions before or after answering for later content review.
- Swipe between topics or choose from a list by level on iPhone.
- Search English and Turkish words on iPhone, filter by level and topic, and view word details.

### Changed

- Return home on the web without ending an active session and resume from the same question.
- Show spelling differences in written answers, advance automatically after correct answers, and use a compact completion screen on iPhone.

## [v0.3.3](https://github.com/pitonmert/word-match/releases/tag/v0.3.3) - 2026-12-18

### Added

- Flag study questions on iPhone for later content review, including offline.
- Save the original question, possible answers, submitted response and CSV import key.
- Export pending reports and mark reviewed reports from the API command line.

### Changed

- Show accepted written answers in one consistent section after incorrect or revealed answers.

## [v0.3.2](https://github.com/pitonmert/word-match/releases/tag/v0.3.2) - 2026-12-17

### Changed

- Ask missed and revealed questions again at the end of each new iPhone session.
- Show a short completion screen after the last correct answer.
- Use neutral backgrounds and separate colors for actions and answer feedback on iPhone.

### Fixed

- Preserve the retry round across app restarts and device takeovers.
- Keep the written answer and keyboard in place while showing feedback.

## [v0.3.1](https://github.com/pitonmert/word-match/releases/tag/v0.3.1) - 2026-12-14

### Changed

- Load the active session on iPhone and show answer feedback immediately,
  while saving answers to the shared account in the background.
- Reuse the study request verification token across answers.

### Fixed

- Keep unsent iPhone answers across app restarts and retry them in order.
- Preserve server progress when another device takes over, and acknowledge
  a retried answer without counting it twice.

## [v0.3.0](https://github.com/pitonmert/word-match/releases/tag/v0.3.0) - 2026-12-13

### Added

- Added an iPhone app with persistent sign-in, topic and review sessions,
  written and multiple-choice questions, and categorized results.
- Added a home screen action to resume active work and pending results
  across launches, with explicit takeover and server-based recovery
  when an answer response is lost.
- Added Cloudflare Access sign-in and automatic token renewal for the
  iPhone app's production HTTPS connection.

### Fixed

- Show the completed topic on the iPhone home screen when results are pending,
  and keep loaded results accessible during a connection failure.
- Restore keyboard focus between written questions and after cancelling a
  deferral. Keep answer actions usable at large text sizes.

### Security

- Update React Router, cross-spawn, and the minimatch dependency chains.
- Align the API and test projects' Identity and EF Core packages at 10.0.16
  and use ASP.NET Core 10.0.16 in the published API image.

## [v0.2.4](https://github.com/pitonmert/word-match/releases/tag/v0.2.4) - 2026-11-19

### Changed

- Removed the focus-only border highlight from written answers while
  preserving answer feedback colors.

### Fixed

- Automatically focused written questions and resumed typing from blank
  areas without losing the first character or existing drafts.
- Made Escape release focus from question and navigation controls without
  moving it elsewhere, including skill deferral confirmations and interim results.
- Prevented asynchronous answer feedback from restoring Escape-dismissed
  focus while keeping automatic focus for each new written question.
- Prevented Enter from activating a dismissed control or continuing an
  unfocused answered question.
- Allowed Enter to open session results after the final correct written answer.
- Kept written answers read-only during submission to preserve the submitted text.

## [v0.2.3](https://github.com/pitonmert/word-match/releases/tag/v0.2.3) - 2026-11-17

### Security

- Updated Zod to 4.6.7 to address a runtime dependency vulnerability.
- Updated Vite, Vitest, shadcn, and transitive development dependencies
  to address reported security vulnerabilities.

## [v0.2.2](https://github.com/pitonmert/word-match/releases/tag/v0.2.2) - 2026-11-17

### Added

- Added wrapping arrow-key navigation and Enter activation for question
  options while preserving number shortcuts and native keyboard focus.

### Fixed

- Suppressed mouse hover effects throughout the question area during keyboard
  use, including the show-answer button and after advancing to the next question.
- Made the first stationary mouse click while the cursor is hidden restore
  mouse mode without activating a control; clicks after movement work normally.
- Hid the question-page mouse cursor during keyboard use, restoring it on
  mouse movement, mouse press, or interim result browsing.
- Matched keyboard option highlighting to mouse hover and cleared it when
  switching back to the mouse, preserving touch input and answer colors.
- Restored question-title focus after answer feedback so Enter continuation
  does not get stuck on a disabled option.
- Prevented Enter from submitting a previously focused answer option in
  mouse mode until keyboard navigation resumes.

## [v0.2.1](https://github.com/pitonmert/word-match/releases/tag/v0.2.1) - 2026-10-22

### Added

- Added a correct-answer list to completed Study sessions alongside the
  existing shown-answer and wrong-answer lists.

### Changed

- Replaced the completion review dialog with always-visible, color-coded
  result tabs that also display the session counts.
- Unified result browsing across question and completion screens, with
  animated tab transitions, native horizontal swiping on touch devices,
  reduced-motion support, and a shared vertical scrollbar.
- Kept completion actions in place across tabs by reserving space for four
  complete result rows, with consistent row spacing.
- Made empty interim result lists available from the question counters and
  added desktop tooltips explaining their actions.

### Fixed

- Prevented answer and continue keyboard shortcuts from acting on hidden
  questions while browsing interim results.
- Restored question focus when leaving interim review, supported Escape to
  return, and preserved written answer drafts.
- Smoothed result height and scrollbar transitions as lists grow or shrink.

## [v0.2.0](https://github.com/pitonmert/word-match/releases/tag/v0.2.0) - 2026-09-12

### Added

- Added an idempotent content bootstrap command backed by stable CSV
  `ImportKey` values, preserving existing word relationships during
  legacy-data adoption. Establishes an explicit 700-word curriculum across 66
  ordered topics.
- Added an authenticated Study API with server-authoritative question
  snapshots, two active written mastery dimensions and a fixed review schedule.
- Added explicit `LearningGroupSortOrder` data to curriculum word links.

### Changed

- Changed topic Study sessions to complete the selected topic's first
  unfinished learning group without a fixed question cap: all words are first
  asked with written recognition, then the same words are asked in shuffled
  written recall order. A word and its topic progress only complete after both
  directions have been answered. Separate review sessions remain capped at ten
  and contain only due, previously answered word–dimension pairs.
- Added a two-layer topic progress bar: completed words use the primary fill,
  while words answered only through written recognition appear as a muted
  leading fill.
- Changed the start screen into a plain page outside the fixed question card,
  showing the next action, its topic progress, `Konu değiştir` and
  `Devam et`. The long level/topic list opens in its own dialog. The
  question screen keeps the fixed question-card design.
- Changed `/` from a category-selection hub into the Study home; the active
  session now lives at `/session/{sessionId}`.
- Changed curriculum progress to derive from the two written mastery records
  of each word. A word completed in an early selected topic is shared with the
  ordered curriculum and is not introduced again later.
- Moved the theme control into the account menu with icon-only light and dark
  choices.
- Changed the word catalog into a user-independent read-only list. The
  per-word "last result" column and its filter are gone until the mastery view
  replaces them.
- Changed API container validation to require `Content/Words.csv` in publish
  output.
- Merged the separate word-content and curriculum-membership bootstrap
  sources into a single `Words.csv`; each row now carries a word and its
  package placement together, so a word can no longer exist outside a
  package. The `bootstrap words` and `bootstrap curriculum` commands became
  one `bootstrap words` command.
- Removed the bootstrap-time locks that froze a package's order, level, and
  word membership once user progress existed. Progress is tracked entirely
  per word (`UserWordMastery`, `UserWordIntroduction` carry no
  `CurriculumUnitId`), so re-curating package structure never affects a
  user's existing standing — content, including package placement, is now
  always freely editable.

- Added `POST /api/study-sessions/{id}/deferrals`, which pauses one skill for
  10 minutes. It finishes the current session without recording unanswered
  questions; the next session is planned without that skill and no mastery or
  review-date change is made.
- Added `POST /api/study-sessions/continue`. It resumes an active session
  before starting new work, while explicit topic changes require confirmation
  before replacing that active session.
- Added an explicit `Retired` state for curriculum topics dropped from the
  content source. Retired topics disappear from planning and topic selection
  while their word links, user progress and answered session snapshots are
  preserved.

### Fixed

- Fixed starting a Study session on two devices at the same time returning a
  server error. The unique index that keeps a user to one active session is now
  honoured; only the device that started the session can continue it.
- Fixed a cross-device race after completion: the device viewing results keeps
  its `Devam et` right until it continues or returns home, so another device
  cannot start a competing Study session in between.
- Added an explicit `Bu cihazdan devam et` action for an authenticated second
  device to take over active work or an open result continuation immediately.

### Removed

- **Breaking.** Replaced the package curriculum with a `Level → ordered Topic
→ ordered word` spine. `CurriculumUnit`/`CurriculumUnitWord` and the
  `UnitTitle` concept are gone; a topic's identity is its `(Level, Topic)`
  pair and headings such as `A1 · Hayvanlar` are derived rather than stored.
  Topic order is now explicit data in `Words.csv` (`TopicSortOrder`,
  `WordSortOrder`, `LearningGroupSortOrder`) instead of being derived at runtime from the `WordTopic`
  enum's declaration order. The 700 words now sit in 66 topics.
- **Breaking.** Removed the study-type and skill selection from the start
  screen along with `StudyPath` (`Guided`/`Discovery`) and `StudyFocus`. There
  is one Study flow: the system opens the learner's current curriculum topic
  and `Konu değiştir` picks another one without creating a separate mode or
  path. Skill dimensions remain in the backend and the mastery model; only the
  selection layer is gone.
- **Breaking.** Collapsed the migrations into a new `InitialCreate` for the
  topic curriculum. `CurriculumUnits`, `CurriculumUnitWords`,
  `StudySessions.Path`, `StudySessions.Focus` and `UserWordIntroductions.Path`
  no longer exist; databases must be rebuilt and repopulated with the
  bootstrap command.
- **Breaking.** Removed the category-based Practice flow: the `/api/categories`
  and `/api/practice-sessions` endpoints, the `/practice` routes, and the
  `PracticeSessions`, `PracticeSessionWords` and `UserWordProgress` tables.
  Study is now the only learning flow and `UserWordMastery` the only progress
  ledger.
- **Breaking.** Collapsed the twenty incremental EF Core migrations into a
  new `InitialCreate` for the common introduction model. The clean test
  database was dropped and rebuilt in place; it must be repopulated with the
  bootstrap command.

## [v0.1.0](https://github.com/pitonmert/word-match/releases/tag/v0.1.0) - 2026-08-13

### Added

- Published the initial public baseline for Word Match.
- See [README.md](README.md) for project overview, architecture, setup, and usage details.
