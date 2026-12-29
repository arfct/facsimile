# Cover sheet wording

The rules for the words on anything Facsimile prints: who writes each kind of
text, the register, the vocabulary, the formats, how long a line can be, and
how to word a new template. They are read off the twelve cover sheets on the
Figma board, written 2026-12-12.

- Layout, type and fitted lines: [`cover-sheets.md`](cover-sheets.md).
- Board: [Facsimile: cover sheets](https://www.figma.com/design/NUdr43gEAytFsmX1Zc9atW), frame `3:2`.
- The length figures come from [`tools/fit.py`](../../tools/fit.py) and from the board's measured text.

The board is the evidence, and Nicholas approved it as drawn on 2026-12-12.
The rules below are a reading of it. Where the board disagrees with itself,
[Not settled](#not-settled) says so.

## Three kinds of text

Every string on a sheet is one of three kinds. The kind decides who writes it
and what may be done to it.

| Kind | Written by | Examples | Treatment |
|---|---|---|---|
| **Fixed** | The template | `TRANSMITTAL COVER SHEET`, `TO`, `PLEASE REPLY`, `DO NOT LEAVE IN THE TRAY` | Written once, by us, under the rules in this document |
| **Filled** | The server | `NICHOLAS`, `12 DEC 2026  09:14`, `03`, `FX-000218`, the TTI line | Formatted as under [Filled text](#filled-text). Upper case. |
| **Written** | The sender | The `RE` line and the message | The message prints as typed. The `RE` line prints in upper case. Neither is reworded, corrected or trimmed. |

A template never puts words in the sender's mouth. Fixed text speaks for the
form and the machine. `MARGOT SENT A FAX` reports a fact the server knows;
`MARGOT SAYS HELLO` would be a message Margot didn't write.

## Register

The sheets are office paperwork, filled in correctly, about dinner.

1. **Use the paper form's own words.** Each form is a real kind of paper, and its labels are the ones that paper carries: `ROUTING SLIP`, `WHILE YOU WERE OUT`, `TRANSMISSION REPORT`, `REMOTE MACHINE`, `INCL. COVER`, `ATTN`. A label nobody has seen on paper is the wrong label.
2. **Change the medium and nothing else.** Where the paper form names another medium, swap in the fax and keep the rest. The phone-message pad's `TELEPHONED`, `PLEASE CALL` and `WILL CALL AGAIN` became `FAXED`, `PLEASE FAX BACK` and `WILL FAX AGAIN`: the same boxes in the same order.
3. **The form keeps a straight face.** Fixed text states and instructs. It has no exclamation marks, no puns, no greeting, and no comment on itself. No fixed text on the board says the fax is fun, small or old-fashioned.
4. **At most one line per form bends.** One line may be stricter or more literal than the occasion needs, said in the same flat voice as the rest. The board has five:
   - `01`: `IF IT REACHED YOU BY MISTAKE, KEEP THE PAPER AND TELL NOBODY.`
   - `03`: `DO NOT LEAVE IN THE TRAY`
   - `10`: `READ AND SHRED`, as the fourth of four check boxes
   - `11`: `YOU ARE HERE`, on the addressee's row
   - `12`: the three swapped check boxes, which count as one

   Seven sheets have none. A form doesn't need one.
5. **Name only paper and the machine.** Fixed text mentions pages, the cover, the tray, the machine, the transmission. No string on the board mentions an app, a phone, a screen or a link. The sender's link is filled text and prints with no fixed words around it: no `SCAN`, no `REPLY AT`.
6. **Instructions are imperatives.** `FAX BACK.` `PASS IT ON WHEN READ.` `DO NOT LEAVE IN THE TRAY`. `PLEASE` appears only in check boxes that paper forms print that way (`PLEASE REPLY`, `PLEASE COMMENT`, `PLEASE FAX BACK`).
7. **`YOU` appears only where the paper form says it.** `WHILE YOU WERE OUT`, `YOU ARE HERE`, `IF YOU DID NOT RECEIVE ALL 03 PAGES`, `IF IT REACHED YOU BY MISTAKE`.

## Vocabulary

| Word | Use |
|---|---|
| `FAX` | The thing sent, and the verb: `A FAX FOR`, `FAX BACK`, `FAXED`. `MESSAGE` is the sender's text inside it, and only as a label. |
| `FACSIMILE` | The formal masthead word and the product's name: `FACSIMILE TRANSMISSION`. Not used as a verb. |
| `PAGE`, `PAGES` | Sheets in the fax. The count includes the cover. |
| `COVER` | This sheet. `END OF COVER`, `INCL. COVER`. |
| `TRANSMISSION` | The act of sending, in mastheads and reports |
| `MACHINE` | A machine, in a transmission report: `REMOTE MACHINE` |
| `REPLY` | What the recipient may do. `REPLY REQUESTED BY`, `PLEASE REPLY`, `READ AND REPLY`. |

### Labels

One meaning has one label, except where the paper form uses another.

| Meaning | Label | Variants on the board |
|---|---|---|
| Recipient | `TO` | `ATTN` and `ATTENTION` on attention forms (`08`, `09`); `A FAX FOR` and `FAX FOR` as kickers (`05`, `07`, `10`); `REMOTE MACHINE` in a report (`06`) |
| Sender | `FROM` | `TRANSMISSION FROM` as a kicker (`04`); `SENDER` in a report (`06`) |
| Recipient's or sender's number | `FAX NO.` | `FAX` in a cell (`02`) |
| Date and time | `DATE` | `DATE` and `TIME` as two cells (`02`, `12`); `START` in a report (`06`) |
| Page count | `PAGES` | `PAGE` over a fitted `1/3` (`08`) |
| Subject | `RE` | None. Issue #1's memorandum uses `SUBJECT`, as memos do. |
| Sender's text | `MESSAGE` | `COMMENTS` on the ruled form (`02`). Nine sheets print the message with no label. |
| Reference | `REF` | None |

### Abbreviations

Only the ones paper forms use: `ATTN`, `RE`, `REF`, `NO.`, `INCL.`, and `P.`
in the TTI line. Months are three letters. Nothing else is shortened to make
it fit; a line that doesn't fit is reworded.

## Mechanics

- **Upper case** for fixed and filled text. Sentence case survives only in the message.
- **No colon after a label.** The gap and the change of face do that job. The TTI line's `FROM:` is the one exception: it copies what fax machines print.
- **Full stops** end sentences in notices: `FROM MARGOT. 03 PAGES. PASS IT ON WHEN READ.` Labels, mastheads, slogans and check labels have none.
- **The slash** separates items on one mono line, with two spaces each side: `END OF COVER  /  PAGE 01 OF 03`.
- **Digits**, not words, for every number. One spelled-out count is allowed where it is the slogan under the same count in digits: `PAGE ONE OF THREE` under `01/03`.
- **No ampersand, no quotation marks, no brackets** in fixed text. None are on the board.

## Filled text

| Item | Format | Example |
|---|---|---|
| Date and time | Day, three-letter month, year, two spaces, 24-hour time | `12 DEC 2026  09:14` |
| Date alone | Day, three-letter month, year | `12 DEC 2026` |
| Short date | `MM-DD HH:MM`, in a transmission report only | `12-12 09:14` |
| Duration | `MM:SS` | `00:41` |
| Page count | Two digits | `03` |
| Page of pages | Two digits each | `P.01/03` in the TTI line, `PAGE 01 OF 03` in the footer, `01/03` as a masthead |
| Number with country code | Groups separated by spaces | `+1 415 555 0142` |
| Number in a cell | Without the country code | `415 555 0142` |
| Reference | `FX-` and six digits | `FX-000218` |
| Person | The display name, upper case | `MARGOT` |
| Result | One word | `OK`. Issue #1 also names `BUSY`. |
| Sender's link | `HTTPS://FACSIMILE.FYI/TO/`, the handle, `/`, the sender's name. Upper case. The name is cut to 32 characters and percent-encoded, a space as `%20`. With no name, the link ends at the handle. | `HTTPS://FACSIMILE.FYI/TO/7K3M9QXA2F/MARGOT` |

The TTI line is one filled string with fixed punctuation:

```
12 DEC 2026 09:14   FROM: MARGOT  +1 510 555 0188   P.01/03
```

Date and time with one space, three spaces, `FROM:` and the machine name, two
spaces, the number, three spaces, the page of pages.

The footer caption is `END OF COVER  /  PAGE 01 OF 03`.

### Over an attached fax

A fax that is forwarded, or sent again under a cover, prints whole under a
header of its own: the TTI line of the transmission it came in, then one
centred line.

| Line | When |
|---|---|
| `FORWARDED BY NICHOLAS` | The fax was forwarded. The name is the display name of whoever forwarded it, upper case. With no name, `FORWARDED`. |
| `SENT AGAIN` | The sender sent a fax of their own again |

The line reports what was done, as the rest of the fixed text does. It has no
full stop, and nothing on the original sheet under it is reworded. The page of
pages in this TTI line counts the cover and each attached fax; the original's
own TTI line keeps the count it had.

## Length

A line of fixed text is written to a budget. The figures are for the 368-dot
live width.

### Form titles

A title is a fitted line. Fitted at weight 800 from size 96:

| Title | Characters | Lands at |
|---|---|---|
| `IOU` | 3 | Size 96 with 78.6 of tracking: too short to fill at 96 |
| `MEMO` | 4 | Size 96, `wdth` 136.6 |
| `TELEGRAM` | 8 | Size 96, `wdth` 56.5 |
| `MEMORANDUM` | 10 | Size 82, at the axis floor |
| `PRESCRIPTION` | 12 | Size 87, at the floor |
| `RAFFLE TICKET` | 13 | Size 89, at the floor |
| `WHILE YOU WERE OUT` | 18 | Size 57, at the floor |
| `TRANSMISSION REPORT` | 19 | Size 53, at the floor |
| `FACSIMILE TRANSMISSION` | 22 | Size 47, at the floor |
| `NOTICE OF ATTEMPTED DELIVERY` | 28 | Size 39, at the floor |

- **4 to 8 characters** gives a title at full height with width to spare.
- **10 to 13** still stands above 80, fully condensed.
- **18 and over** is a band line, not a poster. The board sets its three long titles small on purpose: `FACSIMILE TRANSMISSION` at 32, `ROUTING SLIP` at 39 and `WHILE YOU WERE OUT` at 30, each above or beside a large name.
- **3 characters** needs to grow. `FAX` and `01/03` are at size 150 on the board.

The letters matter as well as the count: `BARTHOLOMEW` and `CHRISTOPHER` are
both 11 characters and solve to `wdth` 25.3 and 36.3 at weight 700. Run the
fitter on the actual title.

### Slogans and kickers

A slogan is a small fitted line under or over the masthead. Fitted at weight
600, size 22:

| Slogan | Characters | Lands at |
|---|---|---|
| `STOP` | 4 | 99.8 of tracking |
| `A FAX FOR` | 9 | 30.0 of tracking |
| `PAGE ONE OF THREE` | 17 | 6.8 of tracking |
| `DO NOT LEAVE IN THE TRAY` | 24 | 0.9 of tracking |
| `NOT VALID WITHOUT A SECOND HELPING` | 34 | `wdth` 93.6, no tracking |
| `THE BEARER IS OWED ONE DINNER AND NO EXPLANATION` | 48 | `wdth` 36.7, no tracking |

The board's slogans run from 9 to 24 characters. 24 fills the line at this
size with almost no added space. Below 9, the letters are farther apart than
anything on the board; set a line that short as a kicker in live text
(`FAX FOR`, `ATTN`) or let it grow into a masthead.

### Names

A name is filled, so a template can't choose its length. Fitted at weight 700
from size 96, allowed to grow to 150:

| Name | Characters | Lands at |
|---|---|---|
| `JO` | 2 | Size 150, and still 118.0 of tracking |
| `MAX` | 3 | Size 133, `wdth` 150.8 |
| `MARGOT` | 6 | Size 96, `wdth` 101.0 |
| `NICHOLAS` | 8 | Size 96, `wdth` 80.0 |
| `MAXIMILIANO` | 11 | Size 96, `wdth` 34.2 |
| `MARY ELIZABETH` | 14 | Size 87, at the floor |
| `MARGOT AND BARTHOLOMEW` | 22 | Size 49, at the floor |

A template whose masthead is a name is checked with `JO`, `NICHOLAS` and
`MARY ELIZABETH` before it is called done. The words around the name can't
depend on its height: the name's line is 109 dots tall for `JO` and 37 for
`MARGOT AND BARTHOLOMEW`.

### Live text

Integer Roboto Flex is proportional, so budgets are in dots, measured at 384 dots
([Type](cover-sheets.md#type)). An upper-case letter averages 8.0 dots in Bold
10, 8.7 in Regular 13 and 10.2 in Medium 15.

The Bold 10 budgets stand while those roles print in Regular
([Type](cover-sheets.md#type)); Regular is narrower than Bold at 10 for every ASCII character except `_`.

| Text | Size at 384 | Budget | Longest on the board |
|---|---|---|---|
| TTI line | Compact Regular 17 | 368 dots, then one size smaller | The sample line, 59 characters, 365 dots |
| Message | Regular 13 | 368 dots a line, wrapped on spaces | 71 characters, 420 dots, two lines |
| Value beside `RE` | Medium 15 | 344 dots, from 28 to 372 | `DINNER AT OURS`, 125 dots |
| Footer caption | Bold 10 | 368 dots | `END OF COVER / PAGE 01 OF 03`, 173 dots |
| Sender's link | Bold 10 | 368 dots a line; a longer link breaks after the handle | 42 characters for `MARGOT`, 294 dots |
| Check label | Bold 10 | 168 dots: half the width less the box and its gap | `READ AND PASS ON`, 113 dots |
| Notice | Bold 10 | One line of 360 dots | `FROM MARGOT. 03 PAGES. PASS IT ON WHEN READ.`, 298 dots |
| Label | Bold 10 | One or two words | `REPLY REQUESTED BY`, 126 dots |

Check labels are two to four words, and the set on one sheet is parallel:
four that start `READ AND`, or four states of one errand. Four boxes is the
count on every sheet that has them.

## Sample content

The board fills every form with the same fax, so the forms can be compared.

| Slot | Sample |
|---|---|
| Sender | `MARGOT`, `+1 510 555 0188` |
| Recipient | A first name. `+1 415 555 0142`. |
| Date | `12 DEC 2026  09:14` |
| Pages | `03` |
| Reference | `FX-000218` |
| `RE` | `DINNER AT OURS` |
| Message | `Saturday, 7pm. Bring the good olive oil and nothing else. Reply by fax.` |

Sample numbers use the 555 exchange. A new sample fax follows the same shape:
a small domestic errand, one instruction, and a request that makes sense only
by fax. It is written the way a friend writes, because it is the one part of
the sheet the form didn't write.

## Wording a new template

A template can print only what the server has. The slots the board uses:

- Recipient and sender: name and number
- Date and time
- Page count and page of pages
- Reference
- `RE` and the message
- Check boxes
- A reply deadline (`03`)
- The list of recipients of a group fax (`11`)
- The sender's link, from the sender's handle and name, on a form with a `reply` check box
- The transmission's start, duration, mode and result (`06`)

A paper form's field with no slot behind it is left out. It isn't printed
empty and it isn't filled with invented text.

Then, in order:

1. **Find the paper.** Get the real form's wording: its title, its labels in their order, its check boxes, its small print.
2. **Map its fields to the slots.** Keep the form's label for each slot it has. Drop the fields that have none.
3. **Choose the masthead and check its length** against [Form titles](#form-titles) or [Names](#names).
4. **Swap the medium** in any label or box that names one.
5. **Decide whether one line bends**, and which. The candidates are the form's own small print, its last check box, or its slogan. Write it as the form would: an instruction or a statement, in upper case, with no signal that it is a joke.
6. **Write the notice**, if the form has one, as one line of short sentences.
7. **Fill it with the sample fax** and read the sheet top to bottom as the recipient. Every fixed word is either on the paper form or is the one bent line.

### Drafts for forms not yet drawn

Issue #1 lists these. The wording is a draft against the rules above; none of
them is on the board.

| Form | Masthead | Labels and boxes | The bent line |
|---|---|---|---|
| Memorandum | `MEMORANDUM`: size 82 at weight 800 | `TO`, `FROM`, `DATE`, `SUBJECT`, `CC` for the other recipients of a group fax | None |
| Telegram | `TELEGRAM`: size 96, `wdth` 56.5 | `TO`, `FROM`, `HANDED IN` for the time, `WORDS` for the message's word count | None. The telegram's `STOP` between sentences isn't added: the message is the sender's. |
| IOU | `IOU`: needs to grow past 96 | `TO`, `FROM`, `DATE`, `FOR` in place of `RE` | A slogan such as `NOT VALID WITHOUT A SECOND HELPING`: 34 characters, fits at `wdth` 93.6 |

`WORDS` needs a word count, which is not one of the slots above. It is listed
because the server can compute it from the message.

## Not settled

The board disagrees with itself in six places. This document states one form
for each; the board has not been changed to match.

| Item | On the board | This document says |
|---|---|---|
| Page count value | `03 INCL. COVER` (`01`, `03`, `05`), `03` (`02`, `06`), `03 PAGES` (`07`, `10`), `3` (`04`) | Two digits. `INCL. COVER` and `PAGES` are fixed text a template may add. `04`'s `3` is the exception. |
| Footer caption | `END OF COVER  /  384 DOTS  /  8 DOTS PER MM` (`01`), `END OF COVER` (`04`), `END OF COVER  /  PAGE 01 OF 03` (the other ten) | The form the ten use |
| Counts in fitted lines | Padded: `01/03` (`06`). Unpadded: `1/3` (`08`), `3 PAGES FOLLOW` (`09`). | Padded where the count stands alone. A count inside a sentence is unpadded. `08`'s `1/3` is the exception. |
| Number label | `FAX NO.` (`01`), `FAX` (`02`) | `FAX NO.`, with `FAX` where a cell is too narrow |
| Date and time spacing | Two spaces (`01`, `05`, `07`, `08`), one (`09`) | Two |
| Message label | `MESSAGE` (`01`, `12`), `COMMENTS` (`02`), none (the other nine) | `MESSAGE` when labelled. Whether it is labelled is the template's choice. |

Also open:

- **Rules 3 to 5 under Register** are my reading of the board, not something Nicholas stated. The board is consistent with them.
- **Name length.** Nothing limits a display name. `JO` and `MARGOT AND BARTHOLOMEW` both fit badly. A limit, or a second layout for short and long names, is not decided.
- **Overlong written text.** What happens to an `RE` line past 38 characters, or a message past the sheet's length, is not decided: wrap, shrink or refuse.
- **Characters outside A to Z.** No accented, non-Latin or emoji text has been set. Integer Roboto Flex covers U+0020 to U+007E and most of Latin-1; it has no ¤, §, ª, soft hyphen, ¯, ², ³, ¹, º, ¼, ½ or ¾. Whether Roboto Flex covers what senders type was not checked.
- **Who ticks the boxes.** Issue #1 gives the cover page a row of check boxes without saying whether the sender picks them.
- **Languages.** Everything here is English.
