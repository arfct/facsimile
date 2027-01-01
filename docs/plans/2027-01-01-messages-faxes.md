# Faxes in iMessages

Replaces the sample faxes of the Messages prototype with real ones.

## What happens

1. SEND A FAX in Messages opens the FAX sheet, without TO.
2. ADD posts the fax and puts its bubble in the message field. The person sends
   the message. Removing the bubble first deletes the fax.
3. Everyone in the thread sees the fax. PRINT sends it to the machines of
   whoever pressed it.
4. The sender's bubble says WAITING FOR RECEIVER, DELIVERED, PRINTED or SEEN.
5. Without the app, the link opens a page that shows the fax.

## Decisions

- **A secret, not an address.** Messages tells an extension how many others are
  in a thread and never who: no number, no email address. So the message
  carries the fax's ID and a 256-bit secret, and the server keeps its hash.
- **One print per person.** The limit is the number of other people in the
  thread when the fax is added. It is counted by account, so a person with
  three machines uses one.
- **99 hours**, as any fax. Everyone having printed it ends it sooner.
- **The secret stays out of logs.** It is after the `#` in the URL, which a
  browser does not send, and goes to the server in a header whose name
  Cloudflare's logs redact.
- **The sender is not told who printed it**, in a thread of two or of twenty.
  Reports and receipts say `MESSAGES`.
- **Posted when added, not when sent.** An extension may not be running when
  the message goes. A fax added and never sent, where Messages does not say it
  was removed, is held unread until its 99 hours are over.
- **The whole fax is in the thread**, however long. The prototype cut it at 380
  points. Messages in the simulator gave 1,720 when asked.
- **PRINT does not print by itself.** The fax reaches the phone as any other
  does, when the app polls.

## Not done

- Android shows the page and cannot print from it.
- The iPhone app does not open `/f/` links; the bubble is the way in.
- Checked in the simulator only, which never gives a bubble its message. Whether
  live bubbles draw between two phones is open (#198).
