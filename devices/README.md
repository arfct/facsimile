# Devices

Each folder here describes one device the apps can talk to, in data the
iOS and Android apps can both read. A folder holds `profile.json`, which
the apps would load, and `README.md`, which says where every value came
from and what is not verified. The apps do not read these files yet. The
CTP500 and the P1 are still described in code: see
[`docs/plans/2026-12-12-receipt-printers.md`](../docs/plans/2026-12-12-receipt-printers.md).

| Folder | Device | Settings |
|---|---|---|
| [`netum-nt-861/`](netum-nt-861/) | NETUM NT-861, an 80mm ESC/POS receipt printer with a cutter | Beeper, three alarms, density, DIP switches |

Run `python3 tools/device-profiles.py` after changing a profile. It renders
every example from its command's template and compares the bytes.

## A setting is a command with fields, and a toggle points at one field

A setting the phone can change is a **command**: a byte template with
named fields, written as space-separated hex bytes and `{field}`
placeholders.

```json
"cutterAlarm": {
  "bytes": "1F 1B 1F E0 13 14 {enabled} {count} {time} {mode} 0A 00",
  "fields": {
    "enabled": { "type": "bool", "factory": true },
    "count": { "type": "byte", "factory": 4 }
  }
}
```

Field types:

- `bool`: one byte, `01` or `00`.
- `byte`: one byte, with optional `min` and `max`.
- `bits`: one byte built from named bits. Each bit has a position `bit`,
  and optionally a `width` and a `values` map for a field wider than one
  bit.

A **toggle** is a switch on the phone. It names a command and a field,
and for a `bits` field, the bit:

```json
{ "id": "beeper", "label": "Beeper", "command": "dipSwitches", "field": "switches", "bit": "beeperEnabled" }
```

A command writes all its fields at once, so turning one toggle on or off
sends the whole command, with every other field set to the value the
phone holds for it. The NETUM has no command that reads its settings
back, so the phone starts from each field's `factory` value and keeps
what it last sent. A field with `"factory": null` has no known starting
value.

## Every command carries the bytes that were sent

Each command lists `examples`: field values and the exact bytes that went
to the device for them. `verified` says how far each command is known
to work:

- `self-test`: sent, and the printer's own self-test page shows the new value.
- `accepted`: sent, and the printer took it and restarted, but nothing on
  the printer shows the value.
- `decoded`: read from the maker's tool, never sent.

## The other keys

| Key | What |
|---|---|
| `id` | The folder's name |
| `identity` | What the device says it is, and who made its firmware |
| `match` | How to recognise it: Bluetooth names, USB IDs, replies to identity requests |
| `paper` | Paper width, print width, dots a row, cutter |
| `dialect` | `escpos` or `cat`, as in the receipt printer plan |
| `transports` | How to reach it; `null` means not known |
| `status` | The status request, the reply that means online, and how long to wait for it |
| `settingsWrites` | What the device does after a settings command |

## What would change this format

- A device that can report its settings. The `factory` values and the
  phone-held state would then be replaced by a read.
- A setting that is not one command with fixed-width fields, such as a
  text field or a multi-step exchange.
- The apps reading these files. Until then the format has not been tested
  against the code that would consume it.
