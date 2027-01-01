"""Persistent settings for the owned Funcom Director startup INI."""
import hashlib
import json
import re


CONFIG_PATH = 'Tools/Battlegroups/Director/BattlegroupDirector/director_config.ini'
FIELDS = {
    'IncomingCharacterTransfers': ('Incoming character transfers', 'policy', '0'),
    'AcceptOutgoingCharacterTransfers': ('Allow outgoing transfers', 'boolean', 'true'),
    'ShouldDeleteOriginCharactersDuringTransfers': ('Delete the source character after transfer', 'boolean', 'true'),
    'FreeToTransferCharactersFrom': ('Free outgoing transfers', 'boolean', 'false'),
    'FreeToTransferCharactersTo': ('Free incoming transfers', 'boolean', 'false'),
    'ExportCharacterTimeout': ('Export timeout (seconds)', 'seconds', '900'),
    'ImportCharacterTimeout': ('Import timeout (seconds)', 'seconds', '900'),
    'ValidateBeforeImportCharacterTimeout': ('Validation timeout (seconds)', 'seconds', '180'),
}
POLICIES = {'0': 'Default', '10': 'Deny all incoming', '20': 'Accept incoming from private',
            '30': 'Accept incoming from official', '40': 'Accept all incoming'}
KEYS = {key.lower(): key for key in FIELDS}
STATE_FILE = "director-transfer-settings.json"
DOCUMENT_FILE = "director-document.ini"
SECTION = re.compile(r'^\s*\[\s*([^\]]+?)\s*\]\s*(?:[;#].*)?$')
SETTING = re.compile(r'^(\s*)([A-Za-z0-9_]+)\s*=\s*([^;#\r\n]*)([;#].*)?$')


def battlegroup_settings(source):
    section = ''
    for index, line in enumerate(source.splitlines()):
        header = SECTION.fullmatch(line)
        if header:
            section = header[1].lower()
        elif section == 'battlegroup':
            match = SETTING.fullmatch(line)
            if match and (key := KEYS.get(match[2].lower())):
                yield index, key, match


def validate(key, value):
    if not isinstance(value, str):
        raise ValueError(f'Choose a supported value for {key}.')
    kind = FIELDS[key][1]
    value = value.lower().strip()
    if kind == 'boolean' and value in ('true', 'false'):
        return value
    if kind == 'policy':
        label = next((code for code, name in POLICIES.items() if value == name.lower().replace(' ', '')), None)
        if label is not None:
            return label
        if value in POLICIES:
            return value
    if kind == 'seconds' and re.fullmatch(r'[0-9]{1,10}', value) and 1 <= int(value) <= 2147483647:
        return str(int(value))
    raise ValueError(f'Choose a supported value for {key}.')


def configured(source):
    values = {key: field[2] for key, field in FIELDS.items()}
    for _, key, match in battlegroup_settings(source):
        values[key] = validate(key, match[3])
    return values


def overlay(source, saved):
    if not saved:
        return source
    eol = '\r\n' if '\r\n' in source else '\n'
    lines = source.splitlines()
    remaining = dict(saved)
    for index, key, match in battlegroup_settings(source):
        if key not in saved:
            continue
        suffix = ' ' + match[4] if match[4] else ''
        lines[index] = f'{match[1]}{key}={saved[key]}{suffix}'
        remaining.pop(key, None)
    if remaining:
        groups = [index for index, line in enumerate(lines)
                  if (header := SECTION.fullmatch(line)) and header[1].lower() == 'battlegroup']
        if not groups:
            lines.extend(['', '[ Battlegroup ]'])
            groups = [len(lines) - 1]
        insertion = groups[-1] + 1
        lines[insertion:insertion] = [f'{key}={value}' for key, value in remaining.items()]
    return eol.join(lines) + eol


def stock_settings(template):
    return template["world"]["spec"]["utilities"]["director"]["spec"]["configFiles"]["files"]["director.ini"]


def review_blueprint(value):
    """Retain Funcom's configuration names without including secret values."""
    if isinstance(value, list):
        return [review_blueprint(item) for item in value]
    if isinstance(value, dict):
        return {key: ("[managed by the guest]" if isinstance(item, str) and re.search(
            r"password|secret|credential|token|api.?key", str(key), re.IGNORECASE)
                      else review_blueprint(item)) for key, item in value.items()}
    return value


def read_saved(private):
    try:
        values = json.loads((private / STATE_FILE).read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    if not isinstance(values, dict) or values.keys() - FIELDS.keys():
        raise ValueError("The saved Director transfer settings are invalid.")
    return {key: validate(key, value) for key, value in values.items()}


def source_for_start(private, stock, saved):
    try:
        return (private / DOCUMENT_FILE).read_text(encoding="utf-8")
    except FileNotFoundError:
        return overlay(stock, saved)


def validate_document(source):
    if not isinstance(source, str) or not source.strip() or len(source.encode("utf-8")) > 128 * 1024:
        raise ValueError("Enter a Director configuration of up to 128 KiB.")
    if any(ord(character) < 32 and character not in "\r\n\t" for character in source):
        raise ValueError("Director configuration contains an invalid control character.")
    section = False
    for index, line in enumerate(source.splitlines(), 1):
        line = line.strip()
        if not line or line.startswith(("#", ";")):
            continue
        if SECTION.fullmatch(line):
            section = True
        elif not section or not re.fullmatch(r"[^\[\]=\s][^=\s]*\s*=.*", line):
            raise ValueError(f"Expected a Director INI section or setting on line {index}.")
    if not section:
        raise ValueError("Director configuration must contain at least one INI section.")
    configured(source)
    return source.replace("\r\n", "\n").replace("\r", "\n").rstrip("\n") + "\n"


def managed_map_settings(source, maps, managed_deep_desert=False):
    from map_demand import PRIMARY

    values = {}
    section = ""
    for line in source.splitlines():
        if header := SECTION.fullmatch(line):
            section = header[1]
        elif match := SETTING.fullmatch(line):
            key = match[2].casefold()
            if ((section.casefold() == "instancingmodes"
                 and (key == "survival_1" or (managed_deep_desert and key == "deepdesert_1")))
                    or (managed_deep_desert and section.casefold() == "deepdesert_1"
                        and key == "enforcesamehomedimensionforall")
                    or (section in maps and (key in {"enableautomaticinstancescaling", "minservers", "numextraservers"}
                        or (section not in PRIMARY and key == "instancescalingthrottlingseconds")))):
                values[(section.casefold(), key)] = match[3].strip()
    return values


def snapshot(world, template, director, request=None, context=None):
    from map_demand import director_config, restores_stock_deep_desert, uses_fixed_deep_desert

    stock = stock_settings(template)
    saved = read_saved(world.PRIVATE)
    document = world.PRIVATE / DOCUMENT_FILE
    source = source_for_start(world.PRIVATE, stock, saved)
    values = configured(source)
    revision = hashlib.sha256(json.dumps([stock, source, saved, context], sort_keys=True).encode()).hexdigest()
    desired = source
    fixed_deep_desert = uses_fixed_deep_desert(template)
    stock_deep_desert = restores_stock_deep_desert(template)
    managed_deep_desert = fixed_deep_desert or stock_deep_desert
    if context is not None:
        desired = director_config(source, set(context["maps"]), fixed_deep_desert=fixed_deep_desert,
                                  stock_deep_desert=stock_deep_desert)
    if request is not None:
        if not isinstance(request, dict) or request.get("revision") != revision:
            raise ValueError("Director settings changed. Reload them before saving.")
        if request.keys() == {"revision", "source"}:
            if request["source"] != source:
                revised = validate_document(request["source"])
                if context is not None and (
                    managed_map_settings(source, context["maps"], managed_deep_desert)
                    != managed_map_settings(revised, context["maps"], managed_deep_desert)
                ):
                    raise ValueError("Use Edit Battlegroup to change map startup. NextGen manages Director scaling and partition routing.")
                world.save(document, revised)
        elif request.keys() == {"revision", "changes"}:
            changes = request["changes"]
            if not isinstance(changes, dict) or changes.keys() - FIELDS.keys():
                raise ValueError("Only the supported Director transfer settings can be edited.")
            changes = {key: validate(key, value) for key, value in changes.items()}
            changes = {key: value for key, value in changes.items() if value != values[key]}
            if changes and document.is_file():
                world.save(document, overlay(source, changes))
            elif changes:
                world.save(world.PRIVATE / STATE_FILE, json.dumps({**saved, **changes}, sort_keys=True))
        else:
            raise ValueError("Choose Director configuration or transfer changes.")
        return snapshot(world, template, director, context=context)
    path = world.PRIVATE / "components" / director / CONFIG_PATH
    current = path.read_text(encoding="utf-8-sig") if path.is_file() else stock
    active_matches = configured(current) == values
    if document.is_file() and context is not None:
        active_matches = current.splitlines() == desired.splitlines()
    elif managed_deep_desert and context is not None:
        active_matches &= (managed_map_settings(current, context["maps"], True)
                           == managed_map_settings(desired, context["maps"], True))
    return {
        "fields": [{"key": key, "label": label, "kind": kind} for key, (label, kind, _) in FIELDS.items()],
        "policies": [{"value": code, "label": label} for code, label in POLICIES.items()],
        "values": values,
        "revision": revision,
        "restartRequired": not active_matches,
        **({"source": source, "effectiveSource": desired, "context": context}
           if context is not None else {}),
    }
