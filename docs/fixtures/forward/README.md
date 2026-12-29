# Forwarded payloads

What the apps post when a fax is forwarded, or sent again under a cover
([the payload](../../plans/2026-12-29-forward-and-resend.md#the-payload-exactly)).
iOS (`AttachedPayload`), Android and the server's filter test the same files.
The apps match `expected` byte for byte; the filter leaves `expected.html` as
it is.

| Field | What it is |
|---|---|
| `kind` | `forward` or `again` |
| `transmission` | The attached fax as kept: `from`, `to`, `date`, `ref`, `html`, `photos` (how many), and `self` on a self send. Any may be missing. |
| `cover` | The sender's own `article` and how many photos it holds, or null for no cover |
| `timeZone` | The forwarder's, for the date in the `data-fallback` line |
| `sender` | Who forwards it. The payload does not name them; the server puts them in the transmission. |
| `expected.html` | The payload |
| `expected.photos` | What to upload, in order: `photo:0` first, each the cover's or the attached fax's, by its index there |
| `expected.pages` | The attached faxes that print. A cover that is not empty is one more. |
| `expected.error` | In place of the rest: `attachedTooLarge` or `coverTooLarge`, over 16,384 bytes in one `article` |
