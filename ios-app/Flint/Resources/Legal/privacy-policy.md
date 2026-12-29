# Flint privacy policy

Effective date: December 29, 2026

This policy covers the local-only 1.0 release version of Flint for iPhone.
Flint is a personal focus app maintained by the Flint project. Contact the
maintainers through [Flint support](https://github.com/Prakashmaheshwaran/flint-app/issues).

## Your data stays on your device

Flint does not send your personal data to developer servers or analytics or
advertising services. It has no accounts or cloud sync. Local system-display
features, user-initiated local exports and external support choices are
described below. You can use the app without registering.
Experimental developer builds and their local test services are outside
this policy and are not included in the release app.

Flint saves the rules, app groups, website choices, schedules, limits, usage
cooldowns, delayed blocks, voluntary edit-delay preferences, protection
preferences and session information needed for your focus features on your
iPhone. Local state can include usage/open counters, boot/elapsed-time
checkpoints, saved reset zones, accepted-operation receipts, frozen commitment
targets/revisions, queued changes, break or global recovery use, replayable
lifecycle records, optional dual app-deletion guard preferences (for Hardcore
and strict rules, and separately for all finite timed blocks), a bounded
30-entry local usage-cooldown diagnostic trace using a daily process-salted
alias (excluding app selections, raw activity names, event names and arbitrary
error text), a local dismissed travel time-zone notice identifier and focus
history. Travel time-zone guidance reads only your iPhone system time zone and
does not request Location permission. This information is used to apply your
choices and display local summaries. It is not sent to the developers.

## Local focus history, exports and visible reminders

Flint keeps a local focus-session event history for Today, completion and Insights.
It can contain session/operation identifiers, names you enter, protection level, start
and end times, outcome, origin, observed time, time-confidence or uncertainty markers,
and available break/pass/intercepted-open or coverage information. Missing terminal evidence
is shown as unconfirmed rather than a completed session or streak; uncertain gaps reduce
conservative focus totals.
This focus log does not store selected app/package identifiers, Screen Time tokens,
website domains, raw browsing URLs or Apple's usage-report values. Screen usage and
focus-session totals are separate; missing information is not a measured zero.

Flint also stores an aggregate local daily count of times Flint stepped in on
a shielded app (rolling 90-day retention, with no app names, domains, tokens,
rule identifiers or timestamps) and an optional local daily focus target in
minutes. Both stay on your iPhone.

You can choose to export your local focus-session history as a CSV file using
the iOS file export dialog, generated in memory without writing a temporary copy
inside Flint's storage. The exported CSV contains only the 13 local session-summary
and break columns and excludes custom session or rule names, internal identifiers,
selected app identifiers, Screen Time tokens, website domains, shield-stepped-in
counts and reminder notes. Flint dismisses the export dialog automatically if
App Lock engages or Flint moves to the background. Once you save a file, the
destination location or service handles it under its own policy.

Focus history uses a rolling 400-day retention target with bounded local storage;
size limits can remove older records sooner. Active session and bounded recovery records
may be kept so interrupted writes or unreadable history can be handled safely.
The in-app clear-history control clears the displayed historical session log and
aggregate shield-stepped-in counts while preserving an active session. It does
not cancel protection, reset quota/pass use, or promise to erase every local
recovery/diagnostic copy or notification bookkeeping record.
Use the OS app-data/deletion controls below for the broader local-data removal route.

If enabled, focus-end reminders use the planned end time; they do not prove a completed
or uninterrupted focus session. You can also opt in to local heads-up alerts before
a 5-minute break ends or a scheduled block starts. All local Flint notifications use
generic text rather than custom session, rule or app names. You may also set an optional
personal reminder note (up to 70 characters) to appear on Flint's blocked-app screen.
That note is stored locally in Flint's App Group preferences and is kept off Lock Screen
and StandBy widgets, Live Activities, Siri responses, notifications and CSV exports.

Lock Screen widgets, StandBy widgets and locked Live Activities are redacted so
session names, reminder notes, break countdowns and recovery status do not appear
while your iPhone is locked. Flint's Siri and Shortcuts actions (checking status,
starting sessions or blocks, and stopping sessions) require device unlock on a
locked iPhone and use generic phrasing on locked paths. Unlocked Home Screen
widgets and unlocked Live Activities may still display names you choose, protection
level, end/next-time estimates, observation time and local focus summaries, and
notifications may remain visible on OS surfaces until iOS refreshes or removes them.
The optional app PIN does not hide those OS surfaces; review notification and widget
settings and remove displays you do not want.
No account or developer upload is added by these features.

## iOS Screen Time and local storage

Flint uses Apple's Family Controls, Device Activity and Managed Settings APIs
when you authorize Screen Time access. Selections made in Apple's Screen Time
picker use privacy-preserving tokens. If you type custom Safari allow/block
domains, Flint stores those domain strings locally in its shared app-group
preferences. Flint stores your selections, configured
rules and session state locally in its app and shared app-group storage, which
lets its own Screen Time extensions apply your choices. Local usage information
is used for the features shown on your device and is not uploaded to Flint.

If you set Flint's optional app PIN, a salted hash and salt are stored locally
to check it; the PIN is not sent to a server. Apple's Screen Time permissions,
system passcode, device backups and system usage records are controlled by iOS
and your Apple settings.

Apple's usage report is rendered within Flint's report extension and is not exported
to the host focus-history log or a Flint service. Flint's widgets read only local
status/history summaries. iOS Live Activity is optional and defaults off.

## Retention and deletion

Your saved rules and preferences remain on the device until you edit/delete
them or remove the app's stored data. Counters, temporary access and history
change or expire according to the feature that uses them. Flint has no server
copy to restore if local data is lost and no cloud account to delete.

On iPhone, use Delete App, rather than Offload App, to remove Flint and its local
app data. Review Apple's Screen Time and backup settings separately for
system-managed records or backups; deleting Flint does not delete those records
from Apple's system services or an existing device backup.

## Other services and changes

If you choose to contact support or open an external website, that service
handles the information you provide under its own policy. Flint does not
automatically attach your local rules, app inventory, usage or browsing data.
Support issues posted on GitHub are public; do not include personal app selections,
browsing information or other sensitive data in an issue.

We will update this page if Flint's data practices change and show a new
effective date. New data uses requiring permission will be explained before
you choose to enable them.
