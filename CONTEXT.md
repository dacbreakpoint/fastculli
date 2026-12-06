# FastCulli — domain glossary

iPhone + iPad app for calm, fast photo culling against Apple Photos (local) and an optional self-hosted Immich server. Immich mode is strictly non-destructive: the app never deletes anything on the server.

| Term | Meaning |
|---|---|
| **Picked month** | A month the user asked for: it has a Scope. Picking is how anything reaches this phone, apart from the current month while "keep this month fresh" is on. The phone holds only the months being worked on. |
| **Scope** | One month bucket (`YYYY-MM`) for a picked month; the unit the sync engine downloads, estimates and discards. It stores no state: downloading, on the phone or gone is read off its LocalCopies. It keeps three facts only: a Discard asked for that waits for a push (finished by the next successful push, taken back by downloading again), a Discard under way (run again at launch if the app died in it, unless the month holds decisions to push by then, when it waits for the push instead), and a download asked for while there was no way to the server (so the ask outlives the app). It stays once picked, through a discard and after the month is gone. A download intent only; owns nothing on the server. |
| **Asset** | The server-side photo/video record as we know it: id, taken-at, width/height, server `isFavorite`, checksum. Cached metadata, always re-fetchable. |
| **Preview** | The medium-res server-rendered image of an Asset (Immich `preview` size, ≈1440 px). What we download for culling. Never the original. |
| **LocalCopy** | The on-device Preview file for one Asset plus its download state: absent → queued → downloading → local → discarded. `failed` is a retry-counted substate of queued. 0 or 1 per Asset. |
| **Verdict** | The user's decision on one Asset: favourite or not-favourite, with `decidedAt` and a push state: pending → pushed, or conflict. No Verdict = not yet culled. |
| **Push** | Sending pending Verdicts to Immich as `isFavorite` updates, then re-reading to confirm. |
| **Conflict** | The server flag changed since download and differs from the Verdict. Local wins, and it is logged. |
| **Discard** | Deleting LocalCopies of a Scope. Keeps Assets, Verdicts, SyncRuns, LogEntries. Blocked while Verdicts are pending. In the UI it is always "Remove previews" (button, swipe, menu, log), never "discard", "let go" or "delete": the word says what goes and what stays. `Discard` stays the name in code. |
| **Change** | The UI word for a pending Verdict: "12 changes to push", "Push 12 changes to Immich". A change is a heart set or a heart removed that Immich has not got yet; "verdict" stays the name in code and in the engine's log lines. |
| **Done** | A month with every photo looked at and no Verdict pending. It draws as a full bar on the ribbon, and stays done through a discard: reviewed marks and Verdicts live on the Asset and Verdict rows, never on the files. |
| **Mark as done** | For a month culled somewhere else, in the Immich web app say. Immich's favourites stand, every photo not looked at here gets a reviewed mark, no Verdict is written and nothing is sent; queued Previews of the month are dropped from the queue. The month is then Done (and Gone when nothing was downloaded). "Reopen month" takes back exactly the marks it wrote. `MonthMarker` in code. |
| **Gone** | A done month with no Previews on this phone. The hearts, the reviewed marks, the Verdicts and the log stay, and the month can be downloaded again any time. |
| **Pause** | Stopping a running download of a month where it stands. What has not arrived stays queued (LocalCopies in `queued`) and resumes on its own at the next way to the server: the app coming back, the network back, the server answering, Wi-Fi. The UI word since downloads resume; "Stop" is kept only for jobs that are not downloads (looking for new photos, counting). `SyncCoordinator.stop()` in code. |
| **Tidy up** | Discarding every done month that still has Previews. Runs on its own after a push while "tidy up on its own" is set, and is also the "Remove previews · 143 MB" link on Home. |
| **SyncRun** | One execution of download or push: started, finished, counts, bytes, outcome. Listed on the sync status page. |
| **LogEntry** | Timestamped line (level, message, optional asset id) attached to a SyncRun or the app. Lightweight; bounded retention. |
| **Session** | The ordered Asset list the culling viewer walks through (one Scope, sorted by taken-at), the cursor, and the undo stack. Cursor persisted per Scope. |
| **Culling method** | A pluggable input scheme for the viewer (thumb zones, rails, keyboard, swipe) mapped onto the same actions: next, favourite+next, undo, back. Selectable per device. |
| **Zone** | A screen region bound to a culling action: next (the whole right half), heart on/off (top-left), back (bottom-left). Proportional, mirrorable. |
| **Log** | Bounded list of LogEntries: sync run summaries, failures, conflicts, push results, discards. Never one line per file. |
| **Estimate** | Predicted download bytes for a Scope, or for a whole pick: asset count × average Preview bytes, refined from measured downloads. Shown against free space before anything downloads. |

The code is the source of truth for behaviour and layout; architectural decisions and guidelines live in `AGENTS.md` and `CONTRIBUTING.md`.
