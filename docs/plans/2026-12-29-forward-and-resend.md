# Forward a fax, or send it again

Nicholas, 2026-12-29: "make a plan for forwarding or resending faxes - this
may involve adding an additional cover sheet."

A received fax gains FORWARD. A sent fax gains SEND AGAIN. Both open the
compose sheet with the fax attached, and a cover sheet is optional. A
forwarded fax prints under the forwarder's own header line, with the original
sheet whole below it.

![Forwarded with no cover, forwarded with a STANDARD cover, and the same payload on today's renderer](img/2026-12-29-forward-and-resend.png)

Left: no cover. Middle: with a cover. Right: what today's renderer makes of
the payload in decision 4. The first two are mocks, stacked from sheets the
current renderer drew at 384 dots.

## What is there

Read at `a197b0a`.

- **Both phones keep what a fax was drawn from.** A received fax keeps its
  transmission and photos (`FaxSource`, `ios/Shared/FaxStore.swift`,
  `FaxStore.kt`). A sent fax keeps its HTML and JPEGs, newest 100
  (`ios/Shared/SentFaxes.swift`, `SentFaxes.kt`).
- **The server keeps nothing to forward.** It deletes a fax once every
  transmission is done, so the phone has to upload the content again.
- **A fax ID sends once.** A repeated ID is answered as a retry and sends
  nothing (`sendFax`, `server/src/index.ts`).
- **A photo belongs to the machine that uploaded it.** Another machine's
  photo ID is refused with `unknown-photo`.
- **A payload is one `article`.** The server and the renderer both unwrap a
  second one and keep its content, so two sheets run together.
- **The renderer can number pages** (`page`, `pages`), but
  `transmissionJson` does not send either, so every fax prints `P.01/01`.
- **Limits:** 16,384 bytes of HTML and 8 photos a fax. The compose sheet
  allows 4 photos.

## Decisions

Nicholas settled 7, the first half of 9, and the unmarked repeat in 2 on
2026-12-29. The rest were made by the agent and are open to change.

1. **FORWARD, on a received fax.** TO starts empty. It is hidden while the fax
   prints, and on a fax saved before sources were kept, which has only a
   picture.
2. **SEND AGAIN, on a sent fax.** TO starts as the original recipient and can
   be changed. With no cover it is the same HTML and photos under a new ID,
   with a new reference and date and no mark that it is a repeat. It needs no
   server or renderer change. It is offered in every state. On one still
   WAITING FOR RECEIVER the first copy stays queued, so both can arrive.
3. **The cover is optional and off at first.** The compose sheet shows the
   attached fax, locked, under an ADD COVER row. Adding one gives the usual
   FORM, RE, message and photos. Every existing form works as the cover; there
   is no new form. SEND AGAIN with a cover attaches the original the way
   FORWARD does, labelled `SENT AGAIN`.
4. **The attached fax is a second `article` in the same HTML.**

   ```html
   <article data-form="standard"><h1>Dinner</h1><p>You should come too.</p></article>
   <article data-attached="forward" data-form="stamp" data-checks="reply keep"
     data-from="MARGOT" data-from-number="+151****0188"
     data-from-handle="7K3M9QXA2F" data-to="NICHOLAS"
     data-to-number="+141****0142" data-date="2026-12-12T17:14:00Z"
     data-ref="FX-000218">
     <p data-fallback>FORWARDED FAX. FROM MARGOT, 12 DEC 2026 09:14, FX-000218.</p>
     <h1>Dinner at ours</h1><p>Saturday, 7pm.</p>
   </article>
   ```

   With no cover the first `article` is empty. `data-attached` is `forward`
   or `again`. The new renderer drops the `data-fallback` paragraph. An old
   one prints it, so the original's words are not taken for the forwarder's.
   Keeping it all in the HTML means no new table, and
   [encrypted faxes](2026-12-12-encrypted-faxes.md) would cover it too.
5. **The forwarder's header line comes first.** Each attached sheet opens with
   the forwarder's TTI line and `FORWARDED BY <NAME>`, then the original sheet
   with its own date, FROM and TO. The name in the label comes from the
   transmission, never from the payload.
6. **Pages are counted.** The renderer counts a cover as one page and each
   attached fax as one: `P.01/02`, `02 INCL. COVER`. The original sheet keeps
   its own count.
7. **The original sender's number and QR code stay.** The attached sheet is
   the whole original. The number is the masked one the forwarder's phone
   received. The QR code is drawn from the handle, so whoever holds the paper
   can fax the original sender.
8. **The original is not verified.** The server no longer has it, so a changed
   app could alter the words, the name, the number or the
   handle. The forwarder's line above it says who vouches for it.
9. **The original sender is not told**, and cannot turn forwarding off. The
   compose sheet does not warn about it. The privacy policy gains a sentence.
10. **Forwarding a forward keeps the chain**, up to four articles. Past that
    the oldest covers in between are dropped; the original never is.
11. **Limits.** 16,384 bytes for each article, four articles. Photos stay at
    8 in all: a cover can take what the attached fax leaves, up to 4. Photos
    are uploaded again with their own type; both apps send `image/jpeg` for
    everything today.
12. **To MYSELF**, the attached sheet prints without the forwarder's line or
    label, as [self sends](2026-12-19-print-to-myself.md) do.

## The payload, exactly

Settled for the build, so the server, the renderer and both apps agree.

- **Order.** The first `article` is the cover, or empty for no cover. Each
  later one has `data-attached` and is a direct sibling. The fax being
  forwarded comes next, then whatever was attached to it, newest to oldest. A
  later `article` without a valid `data-attached` is unwrapped, as today.
- **An `article` is empty** when it has no `data-form` and no text or image,
  not counting `data-fallback`. An empty one is not drawn and is not a page.
  An empty attached one stays in the payload, for the name in the next label.
- **Attributes on an attached `article`**, all optional but the first, each
  dropped alone when malformed: `data-attached` (`forward` or `again`),
  `data-form`, `data-checks`, `data-from`, `data-from-number`,
  `data-from-handle`, `data-to`, `data-to-number`, `data-to-handle`,
  `data-date` (ISO 8601), `data-ref`, and `data-self` (empty). They are copied
  from the original transmission's fields. `data-self` marks an original that
  was a self send: its content is drawn alone, with no form or TTI line.
- **`data-fallback`** is kept only on a `p` that is a direct child of an
  attached `article`. For `again` it reads `FAX SENT AGAIN.` in place of
  `FORWARDED FAX.`
- **Header on each attached sheet.** The TTI line is always the current
  transmission's, with that sheet's page number. Under it: `SENT AGAIN` for
  `again`; `FORWARDED BY <NAME>` for `forward`, where the name is the
  transmission's sender for the first attached article and the `data-from` of
  the article before it for the others.
- **Photos** share one numbering, `photo:0` to `photo:7`: the cover's first,
  then the attached ones, renumbered.
- **More than four articles:** drop the attached ones just before the last,
  oldest first, until four are left, with their photos.
- **Size.** The server measures each article after sanitizing, against 16,384
  bytes.

## Steps

Each is one PR, in this order.

1. **SEND AGAIN with no cover**, iOS and Android. The compose sheet learns to
   hold a locked attachment.
2. **Server and renderer.** The allowlist in `allow.json`, both sanitizers,
   the per-article limit, drawing of attached sheets, page counts, the wording
   added to `docs/design/wording.md`. Deployed before step 3. The Pi and the
   Epson path load the production renderer; the phones update theirs when the
   app comes to the front.
3. **FORWARD, and covers on SEND AGAIN**, iOS and Android, with the privacy
   sentence.

If [sender-drawn sheets](2026-12-20-sender-drawn-sheets.md) is built, the
receiver writes the first TTI line and the sender draws the rest, including
the header lines on attached sheets.

## Tests

- **Server:** two articles survive with only the listed attributes; a fifth is
  unwrapped; an article over its limit is refused; a payload with one article
  comes out as it does now; a malformed number or handle is dropped.
- **Renderer:** an attached sheet matches the original drawn alone, dot for
  dot, with its number and QR code, at 384 and 576. The fallback
  paragraph is absent. The label ignores a name put in the payload.
- **Apps:** SEND AGAIN posts a new ID and the stored HTML unchanged. FORWARD
  numbers the cover's photos and the original's without a clash. The payload
  holds the original sender's masked number and handle as received.
- **By hand:** a forward with a cover and a photo from iOS to Android and
  back, on paper at both widths, and one to an app build from before step 2.

## Not covered

- Forwarding from a notification, the widget or the Pi.
- Sending again on its own after a failure.
- Editing the attached fax, or forwarding part of it.
