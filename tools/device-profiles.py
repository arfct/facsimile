#!/usr/bin/env python3
"""Check every devices/*/profile.json: its shape, its toggles, and its examples byte for byte.

    python3 tools/device-profiles.py

Each command's examples are rendered from the command's byte template and compared with the bytes
recorded in the example, which are the bytes sent to the device. The format is in devices/README.md.
"""

import json
import re
import sys
from pathlib import Path

DEVICES = Path(__file__).resolve().parent.parent / "devices"
FIELD = re.compile(r"^\{(\w+)\}$")
HEX_BYTE = re.compile(r"^[0-9A-F]{2}$")
VERIFIED = {"self-test", "accepted", "decoded"}


def encode_bits(field, values):
    if set(values) != set(field["bits"]):
        raise ValueError(f"bits given {sorted(values)}, expected {sorted(field['bits'])}")
    encoded = 0
    for name, spec in field["bits"].items():
        width = spec.get("width", 1)
        value = values[name]
        number = int(value) if isinstance(value, bool) else value
        if not 0 <= number < 1 << width:
            raise ValueError(f"{name}={value} does not fit {width} bit(s)")
        encoded |= number << spec["bit"]
    return encoded


def encode_field(field, value):
    if field["type"] == "bool":
        return int(bool(value))
    if field["type"] == "byte":
        if not field.get("min", 0) <= value <= field.get("max", 255):
            raise ValueError(f"{value} is outside {field.get('min', 0)}..{field.get('max', 255)}")
        return value
    if field["type"] == "bits":
        return encode_bits(field, value)
    raise ValueError(f"unknown field type {field['type']}")


def render(command, values):
    out = []
    for token in command["bytes"].split():
        name = FIELD.match(token)
        if name:
            key = name.group(1)
            out.append(encode_field(command["fields"][key], values[key]))
        elif HEX_BYTE.match(token):
            out.append(int(token, 16))
        else:
            raise ValueError(f"bad token {token!r}")
    return bytes(out)


def check_command(name, command):
    template_fields = {m.group(1) for t in command["bytes"].split() if (m := FIELD.match(t))}
    if template_fields != set(command["fields"]):
        yield f"{name}: template fields {sorted(template_fields)} differ from fields {sorted(command['fields'])}"
    if command.get("verified") not in VERIFIED:
        yield f"{name}: verified must be one of {sorted(VERIFIED)}"
    if not command.get("examples"):
        yield f"{name}: no examples"
    for example in command.get("examples", []):
        try:
            rendered = render(command, example["values"]).hex(" ").upper()
        except (KeyError, ValueError) as error:
            yield f"{name}: example {example['values']} does not render: {error}"
            continue
        if rendered != example["bytes"]:
            yield f"{name}: renders {rendered}, example says {example['bytes']}"


def check_toggle(toggle, commands):
    command = commands.get(toggle["command"])
    if command is None:
        yield f"toggle {toggle['id']}: no command {toggle['command']}"
        return
    field = command["fields"].get(toggle["field"])
    if field is None:
        yield f"toggle {toggle['id']}: {toggle['command']} has no field {toggle['field']}"
    elif field["type"] == "bits":
        spec = field["bits"].get(toggle.get("bit"))
        if spec is None or spec.get("width", 1) != 1:
            yield f"toggle {toggle['id']}: needs a one-bit 'bit' of {toggle['field']}"
    elif field["type"] != "bool":
        yield f"toggle {toggle['id']}: field {toggle['field']} is {field['type']}, not bool or bits"


def check_profile(path):
    profile = json.loads(path.read_text())
    if profile.get("id") != path.parent.name:
        yield f"id {profile.get('id')!r} differs from its folder {path.parent.name!r}"
    for key in ("name", "kind", "match", "dialect", "commands"):
        if key not in profile:
            yield f"missing {key}"
    commands = profile.get("commands", {})
    for name, command in commands.items():
        yield from check_command(name, command)
    for toggle in profile.get("toggles", []):
        yield from check_toggle(toggle, commands)


def main():
    profiles = sorted(DEVICES.glob("*/profile.json"))
    failures = 0
    for path in profiles:
        problems = list(check_profile(path))
        failures += len(problems)
        print(f"{path.parent.name}: {'ok' if not problems else f'{len(problems)} problem(s)'}")
        for problem in problems:
            print(f"  {problem}")
    if not profiles:
        print("no profiles under devices/")
        return 1
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
