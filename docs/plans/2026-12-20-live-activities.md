# Live Activities

A Live Activity on iOS, and an ongoing progress notification on Android,
while a fax is being sent and while a fax is being printed. Asked for by the
owner: "Let's use the existing techniques and let's add a live activity when
sending or printing a fax." The background paths stay as they are (the
standing Bluetooth connect, the silent push at priority 5, the background
refresh `com.artifact.facsimile.poll`; [background printing](2026-12-12-background-printing.md),
[push](2026-12-14-push.md)). No Notification Service Extension and no PushKit.

## What was there

- iOS sends from the compose sheet (`Composer.send`, in `ShareUI`), which runs
  in the app and in the share extension, and prints received faxes through the
  print jobs (`Machine.changeJobs`, `PrintJobs` in `PrintOnce.swift`), in the
  foreground or under background time.
- The server sends each iOS install an alert (`INCOMING FAX`, priority 10)
  and a background push (priority 5) per fax.
- Android prints in the foreground or in `PrintService`, a short
  connectedDevice foreground service whose notification read `PRINTING FAXES`,
  `ON <PRINTER>`, with nothing about which fax or how far it got. Sending
  showed nothing outside the compose sheet.

## Decisions

Made by the agent, open to change.

1. **Two kinds, a few phases each, one copy for both platforms.** An activity
   is either a send or a print. Its attributes are the kind, the other party
   (`TO <NAME>` or `FROM <NAME>`) and a key (the fax's ref, or its ID when it
   has none); its state is a phase, a status line and a step.

   | Kind | Phase | Label | Status | Step |
   |---|---|---|---|---|
   | send | dialing | SENDING FAX | SENDING | 1 of 2 |
   | send | sent | FAX SENT | SENT. REF FX-000025 | 2 of 2 |
   | send | failed | FAX NOT SENT | the sheet's own message, e.g. NOT SENT. … | 1 of 2 |
   | print | waiting | INCOMING FAX | WAITING FOR PRINTER, or NOT PRINTED: <REASON>. WILL RETRY | 1 of 3 |
   | print | printing | PRINTING FAX | PRINTING ON <PRINTER> | 2 of 3 |
   | print | printed | FAX PRINTED | PRINTED ON <PRINTER> | 3 of 3 |
   | print | unconfirmed | FAX SENT TO PRINTER | SENT TO <PRINTER>. NOT CONFIRMED | 3 of 3 |
   | print | failed | FAX NOT PRINTED | NOT PRINTED: <REASON> | as reached |

   The statuses are the roll's print lines (`PrintOnce.line`) without the
   time. All caps, no emoji. The progress is the step, drawn as segments, not
   bytes: `PrinterService` knows only whether none, part or all of a job went
   (`PrintSent`), and a job takes seconds, so a byte count would cost updates
   for little. With updates only on a phase change, `NSSupportsLiveActivitiesFrequentUpdates`
   is not needed.
2. **Printing follows the print jobs.** Every change to the jobs (and every fax
   that arrives) syncs the activities, in one place (`Machine.changeJobs`,
   `Machine.arrive`; `Printer.changeJobs` on Android). A job that is claimed
   (printing) starts an activity if there is none for its fax; an open job
   updates it; a printed, unconfirmed or failed job ends it. A fax on the roll
   with no job (no printer prints faxes) ends its activity at once. That covers
   received faxes, PRINT from a fax's menu and MYSELF prints on this phone's
   printers.
3. **Only the app starts an activity; the share extension does not.**
   `Activity.request` is unavailable in app extensions. The compose sheet
   takes an optional `FaxActivityStarter` that the app passes in, as it does
   its printers (`PhonePrinters`); in the share extension it is nil and a send
   shows only the sheet. On Android the share sheet runs in the app's
   process, so a send from it does post its notification. A MYSELF print drawn in the share extension prints
   when the app next opens (`PendingPrint`), and gets its activity then,
   through decision 2.
4. **A fax that comes while the app is in the background: push-to-start.**
   iOS starts a local activity only while the app is in the foreground. An
   activity can also be started by an APNs push (`apns-push-type:
   liveactivity`, `event: start`, iOS 17.2 and later) to the install's
   push-to-start token (`Activity<FaxActivityAttributes>.pushToStartTokenUpdates`).
   - The app sends that token with its push token, `PUT /v1/machines/:id/push`
     `{ …, "startToken": "<hex>" }`, only while some printer prints faxes: a
     phone with no printer would get an activity that waits for nothing.
     Without one, or turned off, it sends none and the server forgets it.
   - The server keeps it in `push_tokens.start_token` (migration
     `0012_live_activities.sql`) and sends a third push per iOS install with
     one: `apns-topic: com.artifact.facsimile.push-type.liveactivity`,
     priority 10, `aps.event: start`, `attributes-type: FaxActivityAttributes`,
     the print kind, `FROM <NAME>`, the ref as key, phase waiting, a stale date
     10 minutes on, and the same alert title and body as the alert push, with
     no sound (the alert push plays the fax line's sound).
   - The app, when the silent push or the printer's connect wakes it, finds the
     activity by its key in `Activity<FaxActivityAttributes>.activities` and
     updates and ends it locally (decision 2). No per-activity update tokens:
     the app does every update itself, and an activity it never hears about
     goes stale (decision 5).
   - A start token that APNs calls dead (410, or 400 `BadDeviceToken`) is
     cleared; the push token stays.
5. **Ending and staleness.**
   - Sent or printed: dismissed after 60 seconds, long enough to look at the
     Lock Screen when the printer starts, short enough not to pile up; at once
     when another print is still open, so only the newest is left.
   - Failed or unconfirmed: shown 15 minutes with the failure, then gone. The
     roll keeps the line.
   - Every open phase sets a stale date 10 minutes on; each update moves it.
     A stale activity reads `NOT HEARD FROM. <STATUS>`. When the app comes to the foreground it ends any stale activity
     with no open job behind it. iOS itself ends any activity after 8 hours.
6. **The INCOMING FAX alert stays.** It is what asks for notification
   permission and draws attention, it carries the sound, and it is what Android
   posts. It is removed when the fax prints, as before (push plan, addendum).
   On iOS both the alert and the activity show for a fax that comes in the
   background; the activity ends when it prints, the alert is removed then too.
7. **Bluetooth in the background.** Apple's CoreBluetooth documentation says
   an app with an instantiated `CBManager` that has started a Live Activity
   gets its foreground Bluetooth privileges while in the background (scanning
   without the background limits). That is Apple's documentation, not verified
   on a device here; nothing in this change relies on it.
8. **Android matches with one ongoing notification per kind.** The print
   activity is the print foreground service's own notification, `ID 4201`,
   updated in place, and posted the same way when the app prints in the
   foreground (the service's start shows the print under way, if any, else
   `PRINTING FAXES` as before); the send activity is a second notification,
   `ID 4202`, while sending. A MYSELF print on this phone's printers from the
   compose sheet shows on neither platform as a send; on iOS it prints
   through the jobs and gets a print activity (decision 2), on Android it
   prints directly (`SelfPrint`) and shows only in the sheet. Same
   labels, statuses and steps as iOS. On Android 16 (API 36) it is a promoted
   ongoing notification with `Notification.ProgressStyle`, one segment per step,
   a fax machine at each end and a sheet of paper in one of them or on the
   bar between,
   and the step's short word as the status chip (`setShortCriticalText`); below
   36, a standard ongoing notification with a determinate progress bar.
   Success times out after 60 seconds, failure after 15 minutes, as iOS.

## iOS

Built:

- `Shared/FaxActivity.swift`: `FaxActivityAttributes` (kind, party, key;
  state phase, status, step) and the pure parts: labels, steps, stale and
  dismissal times, the state for a print job's state, the sent and failed
  states for a send.
- `Facsimile/LiveActivities.swift`: `LiveActivities` (start, update, end, sync
  with the jobs, end stale ones, push-to-start token), and the pure mapping
  from a `PrintJob` to a state.
- `FacsimileWidget/FaxLiveActivity.swift`: the `ActivityConfiguration` and
  Dynamic Island (compact, minimal, expanded), in the existing widget bundle.
- `Shared/FaxActivityViews.swift`: the Lock Screen view, glyph and step
  segments, in Shared so the app's DEBUG preview draws the same view.
- `ShareUI/ComposeView.swift`: `FaxActivityStarter`; `Composer.send` starts a
  send activity and ends it sent or failed.
- `Machine`: syncs on every jobs change and arrival; `syncPush` sends the
  start token; the app ends stale activities on coming to the foreground.
- `Info.plist`: `NSSupportsLiveActivities`.
- DEBUG launch hooks: `FACSIMILE_LIVE_ACTIVITY=send,print` (also `sent`,
  `printed`, `failed`, `send-failed`) starts sample activities;
  `FACSIMILE_SHOW=live-activities` draws every Lock Screen state in the app,
  as the simulator here could not be locked from the command line.
- `FacsimileTests/LiveActivityTests.swift`: states, labels, the job mapping,
  start/update/end, stale and dismissal times, the server's push-to-start JSON
  decoding as the attributes and state, and when the start token is sent.

### Verified

- `xcodegen generate`, build and `FacsimileTests` on the iPhone 18 Pro
  simulator (iOS 26): build succeeded, 286 tests in 42 suites passed.
- On the simulator, `FACSIMILE_LIVE_ACTIVITY` started real activities: with
  Settings in front, the compact Dynamic Island showed the fax glyph and
  `SENDING`, and for a print the printer glyph and `PRINTING`.
- `FACSIMILE_SHOW=live-activities`: the Lock Screen view in each state
  (sending, sent, not sent, waiting, printing, printed, not printed, stale)
  reads as the table in decision 1.

### Not verified

- The Lock Screen and the expanded Dynamic Island as iOS draws them: the
  simulator could not be locked or long-pressed from the command line here.
- Push-to-start on a phone with real APNs: the token arriving, the server's
  push starting an activity, the app finding it by key and ending it.
- A real print updating and ending the activity, in the foreground or in the
  background, and the 60 second and 15 minute dismissals.
- Decision 7, Bluetooth privileges with an activity running.

## Android

Built:

- `FaxProgress.kt`: the same kinds, phases, labels, statuses and steps, and
  the state for a print job; pure, unit tested.
- `FaxProgressNotifications.kt`: builds and posts the print notification (ID
  4201, shared with `PrintService`) and the send notification (ID 4202),
  ProgressStyle and promoted on API 36 and later, a progress bar below.
- `Printer.changeJobs` syncs the print notification with the jobs;
  `PrintNotification.build` shows the print under way; `PrintService` posts
  the last print's end again after it leaves the foreground, so it stays its
  time; the compose sheet posts sending, then sent or failed.
- `AndroidManifest.xml`: `POST_PROMOTED_NOTIFICATIONS`.
- DEBUG hook `progress=send,print` (also `sent`, `send_failed`, `printed`,
  `failed`) posts sample notifications.
- `FaxProgressTest.kt`, the same cases as the iOS tests.

### Verified

- `./gradlew testDebugUnitTest assembleDebug`: build successful, 263 tests,
  no failures.
- On the API 37 emulator: the sending and printing notifications post as
  promoted ongoing Live Updates (`PROMOTED_ONGOING` in `dumpsys
  notification`), at the top of the shade, with the step segments, and the
  status bar chip reads `PRINTING`. Sent and not printed post as ended
  notifications, which the system groups in the silent section.

### Not verified

- A real print updating the notification through `PrintService`, and the
  ended state staying after the service stops.
- Below API 36 (the progress bar form) on a device or emulator.
- The 60 second and 15 minute timeouts.

## Server

Built:

- Migration `0012_live_activities.sql`: `push_tokens.start_token`.
- `PUT /v1/machines/:id/push` takes an optional `startToken` (iOS only).
- `pushFax` sends the push-to-start push to an install with a start token, and
  clears a dead start token.
- Tests in `test/push.test.ts`: the start token kept and forgotten, bad start
  tokens refused, the third push's headers and payload, a dead start token
  cleared with the push token kept.

### Verified

- `npm ci`, `npm run check` (biome, tsc, the build and render checks,
  vitest): 246 tests in 16 files passed.

### Not verified

- Against real APNs: that Apple accepts the payload and starts the activity.
- The migration on the production D1 database.

## Owner steps

None expected. Live Activities need no capability on the App ID, and
push-to-start uses the existing APNs key and topic suffix.
