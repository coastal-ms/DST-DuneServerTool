"""Open the existing NextGen Director configuration in the guest's vi."""
import base64
from copy import deepcopy
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

import yaml


ROOT = Path("/opt/dst-nextgen-preview")
WORLD_ID = Path("/home/dstlab/nextgen-world/state/world-id")
CONFIG_KEYS = ("spec", "utilities", "director", "spec", "configFiles", "files", "director.ini")


class DirectorYaml(yaml.SafeDumper):
    def represent_str(self, value):
        return self.represent_scalar("tag:yaml.org,2002:str", value, style="|" if "\n" in value else None)


DirectorYaml.add_representer(str, DirectorYaml.represent_str)


def control(action, world_id, payload=None, *, partition=None, timeout=45):
    target = f"{world_id} {partition}" if partition is not None else world_id
    request = f"{action} {target}\n".encode("ascii")
    if payload is not None:
        request += base64.b64encode(json.dumps(payload).encode()) + b"\n"
    output = subprocess.run([str(ROOT / "control-root")], input=request, stdout=subprocess.PIPE,
                            check=True, timeout=timeout)
    response = json.loads(output.stdout)
    if response.get("error"):
        raise ValueError(response["error"])
    return response


def configuration(snapshot):
    context = snapshot["context"]
    document = deepcopy(context["blueprint"])
    document.setdefault("metadata", {})["name"] = snapshot["worldId"]
    spec = document["spec"]
    spec["utilities"]["director"]["spec"]["configFiles"]["files"]["director.ini"] = snapshot["source"]
    advertised_address = context["publicAddress"] or context["address"]
    current_environment = {
        "HOST_DATACENTER_IP_ADDRESS": advertised_address,
        "HOST_DATACENTER_ID": context["datacenterId"],
    }
    for utility in spec["utilities"].values():
        for variable in utility.get("spec", {}).get("envVars") or ():
            if variable.get("name") in current_environment:
                variable["value"] = current_environment[variable["name"]]
    native_sets = {row["map"]: row for row in context["serverSets"]}
    for row in spec["serverGroup"]["template"]["spec"]["sets"]:
        if row["map"] in native_sets:
            native = native_sets[row["map"]]
            row["partitions"] = native["partitions"]
            row["resources"]["limits"]["memory"] = native["resources"]["limits"]["memory"]
    document["nextgen"] = {
        "guestAddress": context["address"],
        "advertisedPlayerAddress": advertised_address,
        "datacenterId": context["datacenterId"],
        "region": context["region"],
        "gamePortBase": context["gamePortBase"],
        "keepWarm": {name: row["keepWarm"] for name, row in native_sets.items() if row["keepWarm"]},
    }
    return document


def render(snapshot):
    return (
        "# Funcom BattleGroup template with the selected NextGen world's settings.\n"
        "# Edit the director.ini block to change Funcom Director settings.\n"
        "# Use Edit Battlegroup for server sets and Change Player IP for the advertised address.\n"
        + yaml.dump(configuration(snapshot), Dumper=DirectorYaml, sort_keys=False, allow_unicode=True)
    )


def parse(path, snapshot):
    if path.stat().st_size > 512 * 1024:
        raise ValueError("The Director YAML is too large.")
    document = yaml.safe_load(path.read_text(encoding="utf-8"))
    files = document
    try:
        for key in CONFIG_KEYS[:-1]:
            files = files[key]
        source = files[CONFIG_KEYS[-1]]
    except (KeyError, TypeError):
        raise ValueError("Keep the existing Director YAML keys and edit the director.ini block.") from None
    if not isinstance(source, str):
        raise ValueError("Keep director.ini as an indented literal block.")
    if document != configuration({**snapshot, "source": source}):
        raise ValueError("Edit the director.ini block. Use Edit Battlegroup or Change Player IP for the other settings.")
    return source


def edit():
    vi = Path("/usr/bin/vi")
    if not vi.is_file():
        raise ValueError("This guest has no vi executable.")
    world_id = WORLD_ID.read_text(encoding="ascii").strip()
    snapshot = control("director-settings-read", world_id)
    original = render(snapshot)
    with TemporaryDirectory(prefix="dst-director-") as directory:
        path = Path(directory) / "director.yaml"
        path.write_text(original, encoding="utf-8")
        while True:
            if subprocess.run([str(vi), str(path)], check=False).returncode or path.read_text(encoding="utf-8") == original:
                return "Director configuration unchanged."
            try:
                source = parse(path, snapshot)
                result = control("director-settings-save", world_id, {"revision": snapshot["revision"], "source": source})
                return ("Saved. Start or restart the battlegroup to apply."
                        if result["restartRequired"] else "Director configuration saved.")
            except (ValueError, yaml.YAMLError) as error:
                print(error)
                if input("Press Enter to edit again or type q to quit without saving. ").strip().lower() == "q":
                    return "Director configuration unchanged."


if __name__ == "__main__":
    try:
        print(edit())
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        print(error)
    input("Press Enter to close. ")
