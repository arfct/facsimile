# Lore

Facsimile is set in a world where the fax machine won. In that world everyone
carries a fax machine, households keep one in every room, and the smartphone
was a fad that lasted a few months of 2006. The product is that story: the app,
the cover sheets and the site all speak from inside it.

The website is deliberately fictional. Its history, figures, magazine and
census are invented and stated with a straight face. Nothing on the site
explains the joke or steps outside the story to say it is one.

This file is the anchor for that story. Copy on the site, cover sheets, sample
faxes and store text that touches the world's history uses the names, dates
and numbers below. A new piece of lore is added here first, then to the site.

## What stays literal

The fiction covers the world, not the product's facts. These are true and stay
true on every page:

- Availability: the platforms, their OS versions, and where each is hosted
  (TestFlight, Play Store testing).
- Printers: the five supported printers, their paper, connections and notes.
- Limits: what the app does not do.
- How it works: claiming a number by text, printing over Bluetooth or the
  network, faxes feeding down the screen when there is no printer.
- `/privacy`, `/terms` and `/support`, apart from their fax-header lines.

## Timeline

| Year | Event | Where |
|---|---|---|
| 1980s and 1990s | Office machines spread, to about 330 million by 2000 | Census chart |
| 1990s | Home machines arrive, about 230 million by 2000 | History section, census chart |
| 1997 | Kevin Kelly describes the fax effect in Wired | Network section (a real quote) |
| 1999 | The pocket fax appears | History section, census chart |
| 2000 to 2005 | Fax mania. Home machines go from about 230 million to about 780 million | History section, census chart |
| March 2003 | *Faxaficionado* runs the bath photo | Figure 03 |
| 2006 | "Smartphones" briefly attempt to take over. Home machines fall back to about 230 million and recover within months | History section, census chart |
| 2010 | Portable machines pass home machines | Census chart |
| 2020 to 2021 | The pandemic. People stockpile thermal paper alongside paper towels, and home machines step up and stay up | History section, census chart |
| 2026 | About 3,100 million pocket faxes in service, about 1,750 million home machines and about 490 million office machines | History section, census chart |

## Fax mania, 2000 to 2005

- Households bought a second machine for the kitchen and a third for the
  bathroom.
- Shops rationed paper to two rolls a customer.
- Wedding invitations read "RSVPs exclusively via fax."
- *Faxaficionado* magazine, March 2003: a woman in a bubble bath reads a fax
  strip with a glass of champagne, the machine on a tray across the tub.

## The "smartphone" fad, 2006

Smartphones are always in quotation marks. They briefly attempted to take
over in 2006, all three kinds of machine dropped for a moment, and the numbers
recovered within months. The site calls it a passing fad.

## The pandemic, 2020 to 2021

During the pandemic, people stockpiled thermal paper alongside paper towels,
and fax use went up at the same time. Shops rationed rolls again, as
in fax mania. Home machines rose from about 1,110 million in 2019 to about
1,670 million by mid 2021 and stayed there: the new habit kept, and growth
carried on from the higher level. Office and portable machines held level
through it. The census chart shows the step with no band or label. Added by
Nicholas, 2026-12-21.

## The census

`site/img/fax-census.png` and its dark copy, drawn by
`tools/census-figure.html`, are the world's record of fax machines in service,
in millions, 1980 to 2026, with three lines: office, home and portable. The
curves in that file are the source for every figure above, and its
`window.check()` returns them. When the lore changes a number, change the
curve, redraw both images, and update the chart's alt text and this file in
the same commit.

## Today, 2026

- "Everyone carries a fax machine now." A phone and a receipt printer pass for
  a pocket fax.
- The fax effect: each person who joins is one more machine everyone else can
  fax. The first machine "was worth nothing. Zero." The second gave it
  "someone to fax to." The quote is Kevin Kelly's, real, from Wired, 1997.
- The machine on your desk stays plugged in. Facsimile does not replace it.
- The machines in the fax room are not on the network.
- Libraries ask for faxes to print quietly.
- A pocket fax lives under a magnet on the fridge, where no model can read it.
- Photos print as "the new Pointillism": a laid table comes out looking like a
  page from a parts catalogue.
- STANDARD is the cover sheet a landlord sends.

## People

- **Margot** sends the sample fax, from `+1 510 555 0188`.
- **Ines** receives it. She lent Margot a casserole dish, which has been to two
  dinners without her and was admired at both.
- Sample numbers use the 555 exchange. The cover-sheet sample fax and its rules
  are in [`wording.md`](wording.md#sample-content).

## Fax headers

Each page opens with a transmit terminal line, as if the page came off a
machine: `FROM: FACSIMILE.FYI`, then `TO: WHOEVER IS AT THE TRAY` on the home
page, `TO: WHOEVER IS READING` on Support, and `RESULT: NG` on the 404, which
reads "The line is fine; the number is wrong."
