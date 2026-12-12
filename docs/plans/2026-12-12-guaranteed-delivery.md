# Guaranteed delivery

Decided on 2026-12-12, after a fax to a number was lost: it went to the one
station on the number when it was sent, that station took it three times
without confirming, and the server ended it as `FAIL` `unconfirmed` and
deleted it. A second station claimed on the number five minutes after the
send never received it.

The rule: the server holds a fax until it has printed, or for 99 hours.

## Decisions

1. No limit on attempts. A `failed` report or an unconfirmed poll puts the
   transmission back in the station's queue; it is never ended for failing.
   This replaces "three times, then `FAIL`" in
   [the first build plan](2026-12-12-first-build.md).
2. A retried transmission goes to the back of the queue, so a fax that keeps
   failing at one station does not hold up the faxes behind it for 99 hours.
3. Held for 99 hours from when the fax was sent (`HOLD_MS`). A cron trigger
   every 15 minutes ends what is left as `FAIL` `expired` and deletes the
   content, so a fax can outlive 99 hours by up to 15 minutes. Photos
   uploaded and never sent go at 99 hours too.
4. A station claimed on a number gets every fax to that number that is still
   held: sent within 99 hours and not done at every station it went to. It
   gets one even when another station on the number has printed it, as long
   as some station's copy is still open; that matches "every station on the
   number gets one".
5. The R2 lifecycle rule goes from 3 days to 5 days, the first whole number of
   days past 99 hours. It is the backstop; the cron does the deleting.

## Not changed

- Delivery is per station, as before. A station that never confirms (a lost
  or abandoned install) keeps its copy, and the content, for 99 hours.
- Why the station in the lost fax took it without confirming is not known
  yet. That is a client bug to find separately; this change makes the server
  keep the fax while it is found.
