# Facsimile on a Raspberry Pi

`facsimile_pi.py` makes a Raspberry Pi a Facsimile machine that prints on a receipt printer. It is a machine of kind `bridge`: it claims an address, long-polls its queue, renders each fax, prints it, and confirms it printed. It has no screen.

It renders with the server's own renderer: `https://facsimile.fyi/render/` in headless Chromium, the page the apps load in their WebViews. A fax on paper from the Pi matches the apps. The PNG is thresholded at 128 into 1 bit, as `Threshold.kt` does, and sent as the ESC/POS job `RasterJobs.kt` builds.

Tested on travelpi: Raspberry Pi OS (Debian 13, trixie), a NETUM NT-861 on the LAN at TCP 9100.

## Install

On the Pi:

```sh
curl -fsSL https://facsimile.fyi/pi/install.sh | sh
```

From a checkout, `./install.sh` in this folder does the same with the files beside it. Piped, it downloads `facsimile_pi.py` and `facsimile-pi.service` from the same place. The site serves the files as deployed from `main` (`server/scripts/assemble-site.mjs` copies them); set `FACSIMILE_PI_URL` to fetch them elsewhere, such as `https://raw.githubusercontent.com/arfct/facsimile/<branch>/pi`.

It installs `chromium`, `python3-pil` and `python3-websocket` with apt, puts the script at `~/.local/bin/facsimile-pi`, and installs a user service, `facsimile-pi.service`, with lingering on so it runs at boot without a login.

## Set up

```sh
facsimile-pi claim you@example.com          # asks for the code sent to the address
facsimile-pi scan                           # finds printers on TCP 9100 on the local /24
facsimile-pi printer network 10.0.5.35      # identifies it and picks the profile
systemctl --user enable --now facsimile-pi
journalctl --user -u facsimile-pi -f
```

`claim --token <token>` joins an address with another machine's token instead of a code. The config, with the machine's token, is `~/.config/facsimile-pi/config.json`, mode 600.

## Printers

- `network host[:port]`: raw ESC/POS on TCP 9100, one connection a job. It asks DLE EOT 1 first and does not send to a printer that says it is offline.
- `usb /dev/usb/lp0`: through the kernel's `usblp` driver. No status.
- `file <folder>`: no printer. Each fax is written as `<id>.png` and `<id>.bin`, the job.

Profiles:

- `nt861`: NETUM NT-861 (ZYWELL P80; its Bluetooth name is exactly `TM-m30III`, an Epson's is `TM-m30III_xxxxxx`). 576 dots, stored bands (`GS ( L`), cut, turned 180° so the bottom comes out first.
- `tmm30iii`: Epson TM-m30III (answers `EPSON` and `TM-m30III`, or `TM-m30III-H`). 576 dots, `GS v 0` (`--bands on` sends stored bands), cut, no beep (no buzzer), turned 180°.
- `escpos80`: any 80 mm ESC/POS printer. 576 dots, `GS v 0`, cut.
- `escpos58`: any 58 mm ESC/POS printer. 384 dots, `GS v 0`, no cut.

`facsimile-pi printer --cut on|off --beep on|off --rotate on|off --bands on|off` sets the switches.

## Other commands

- `facsimile-pi status`: the machine, the printer's status, and how many faxes the server holds for it.
- `facsimile-pi run --once`: prints what is queued, then exits.
- `facsimile-pi render fax.json out.png [--print] [--photo a.jpg]`: renders a transmission file, and prints it with `--print`, without the queue.
- `facsimile-pi send ~HANDLE --re "Lunch" --text "Thursday?"`: sends a text fax.

## How a fax goes

1. `GET /v1/machines/{id}/poll?wait=25`. 204 is nothing; poll again.
2. Each photo: `GET /v1/transmissions/{id}/photos/{n}`, passed to the renderer as a data URL.
3. `window.facsimile.render(transmission, {dots, photos})`, then a screenshot of the sheet at 1 device pixel a dot.
4. The job to the printer.
5. `POST /v1/transmissions/{id}/printed`. On any failure, `POST .../failed` with the reason, and the server queues it again.

The confirmation comes after the printer took the sheet, so the server records the sender's receipt as delivered and printed at once (docs/plans/2026-12-20-viewed-printed.md). The Pi has no RECEIPTS setting and reports nothing else.

A fax already printed whose confirmation was lost is confirmed again, not printed again: the ids printed in the last 100 hours are kept in `~/.local/state/facsimile-pi/printed.json`. Every rendered fax is kept as a PNG in `~/.local/state/facsimile-pi/faxes/`.

## Tests

```sh
python3 -m unittest
```

The job, status, identity and address cases are the Android app's (`RasterJobsTest`, `FastPrintingTest`, `NetPrinterTest`), byte for byte.
