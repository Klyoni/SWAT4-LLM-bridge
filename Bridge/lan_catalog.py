"""Read the stock multiplayer loadout catalog from the installed game."""

from pathlib import Path
import re

POCKETS = ("PrimaryWeapon", "SecondaryWeapon", "EquipOne", "EquipTwo", "BodyArmor", "HeadArmor")
LABELS = ("primary", "secondary", "equipment one", "equipment two", "body armor", "headgear")
CLASS_ID = re.compile(r"(?:SwatEquipment\w*|SwatProtectiveEquipment\w*|SwatAmmo\w*)\.[A-Za-z0-9_]+", re.I)


def sections(path):
    try:
        raw = path.read_bytes()
    except FileNotFoundError:
        return {}
    for codec in ("utf-8-sig", "cp1252"):
        try:
            data = raw.decode(codec)
            break
        except UnicodeError:
            continue
    else:
        data = raw.decode("latin-1")
    current = []
    result = {}
    for line in data.splitlines():
        line = line.strip()
        if line.startswith("[") and line.endswith("]"):
            current = result.setdefault(line[1:-1].casefold(), [])
        elif not line.startswith((";", "#")) and "=" in line:
            key, value = line.split("=", 1)
            current.append((key.strip().casefold(), value.strip().strip('"')))
    return result


def load_catalog(system, team):
    stock = sections(system / "SwatEquipment.ini")
    if team not in (0, 1):
        raise ValueError("invalid team")
    allowed_team = ("teamvalid_swatonly", "teamvalid_suspectsonly")[team]
    metadata = {}
    result = []
    for index, pocket in enumerate(POCKETS):
        records = []
        for key, value in stock.get(f"pocket_{pocket}".casefold(), []):
            if key == "equipmentclassname":
                records.append({})
            if records:
                records[-1][key] = value
        options = []
        for record in records:
            class_id = record.get("equipmentclassname", "")
            if (not CLASS_ID.fullmatch(class_id)
                or record.get("bselectable") not in ("1", "True", "true")
                or record.get("validity", "").casefold() not in ("netvalid_all", "netvalid_mponly")
                or record.get("teamvalidity", "TEAMVALID_All").casefold() not in ("teamvalid_all", allowed_team)):
                continue
            package, name = class_id.split(".")
            if package not in metadata:
                metadata[package] = sections(system / f"{package}.int")
            config = stock.get(class_id.casefold(), [])
            localized = metadata[package]
            info = dict(localized.get(name.casefold(), localized.get(class_id.casefold(), [])))
            properties = dict(config)
            ammo = next((value for key, value in config
                         if key == "playerammooption" and CLASS_ID.fullmatch(value)
                         and value.casefold().startswith("swatammo")), "")
            if index < 2 and not ammo:
                continue
            title = info.get("friendlyname") or properties.get("friendlyname") or name
            description = info.get("description") or properties.get("description") or ""
            description = " ".join(description.replace("||", " ").split())
            options.append((class_id, ammo, title, description))
        if not options:
            raise ValueError(f"no enabled equipment for {pocket}")
        result.append(options)
    return result


def format_catalog(catalog):
    return "\n".join(
        f"{label}: " + " | ".join(
            f"{i}. {title}: {description}" if description else f"{i}. {title}"
            for i, (_, _, title, description) in enumerate(options, 1)
        )
        for label, options in zip(LABELS, catalog)
    )


def resolve_selection(catalog, answer):
    if not re.fullmatch(r"\s*\d+(?:\s*,\s*\d+){5}\s*", answer):
        raise ValueError("invalid loadout format")
    wire = []
    for i, (slot, options) in enumerate(zip(answer.split(","), catalog)):
        number = int(slot)
        if not 1 <= number <= len(options):
            raise ValueError("invalid loadout index")
        class_id, ammo, _, _ = options[number - 1]
        wire.append(class_id)
        if i < 2:
            wire.append(ammo)
    return ",".join(wire)
