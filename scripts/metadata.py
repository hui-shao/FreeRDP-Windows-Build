"""Record the resolved vcpkg graph and write an SPDX 2.3 package inventory."""
import argparse
import hashlib
import json
import os
import re
import shutil
from datetime import datetime, timezone
from pathlib import Path


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def write_json(path, data):
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def sha256(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def installed_packages(path, triplet):
    packages, features = {}, {}
    for paragraph in path.read_text(encoding="utf-8").split("\n\n"):
        record = dict(line.split(": ", 1) for line in paragraph.splitlines() if ": " in line)
        if record.get("Architecture") != triplet or record.get("Status") != "install ok installed":
            continue
        name = record["Package"]
        if "Feature" in record:
            features.setdefault(name, []).append(record["Feature"])
        else:
            packages[name] = record
    for name, package in packages.items():
        package["Features"] = sorted(features.get(name, []))
    if not packages:
        raise ValueError(f"No installed vcpkg packages for {triplet}")
    return packages


def resolved_version(package):
    version = package["Version"]
    port_version = package.get("Port-Version", "0")
    if port_version != "0" and "#" not in version:
        version += f"#{port_version}"
    return version


def package_entry(identifier, name, version, location, license_code="NOASSERTION", **fields):
    return {
        "SPDXID": identifier,
        "name": name,
        "versionInfo": version,
        "downloadLocation": location,
        "licenseConcluded": "NOASSERTION",
        "licenseDeclared": license_code,
        "copyrightText": "NOASSERTION",
        "filesAnalyzed": False,
        **fields,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("mode-root", "vcpkg-root", "project"):
        parser.add_argument(f"--{name}", type=Path, required=True)
    parser.add_argument("--triplet", required=True)
    arguments = parser.parse_args()
    root = arguments.mode_root
    info = read_json(root / "metadata-input.json")
    lock = read_json(arguments.project / "config" / "versions.json")
    packages = installed_packages(root / "vcpkg-installed" / "vcpkg" / "status", arguments.triplet)
    mode = info["mode"]
    free = info["freerdp"]
    upstream = f"https://github.com/FreeRDP/FreeRDP/tree/{free['commit']}"
    repository = f"{free['commit']}-{info['repositoryCommit']}-{mode}"
    scope = os.environ.get("GITHUB_SERVER_URL", "https://github.com")
    slug = os.environ.get("GITHUB_REPOSITORY")
    namespace = (f"{scope}/{slug}/spdx/{repository}/{os.environ.get('GITHUB_RUN_ID', '')}"
                 if slug else f"https://spdx.org/spdxdocs/FreeRDP-Windows-Build-{repository}")
    prefix = f"SPDXRef-{mode}-"
    app = prefix + "FreeRDP"
    relationships = [{"spdxElementId": "SPDXRef-DOCUMENT", "relationshipType": "DESCRIBES",
                      "relatedSpdxElement": app}]
    entries = [package_entry(app, "FreeRDP", info["version"], upstream, "Apache-2.0",
                             sourceInfo=f"Official Git commit {free['commit']}")]
    evidence = root / "compliance" / "recipes"
    recipe_sources = [arguments.project / "ports", arguments.vcpkg_root / "ports"]
    share = root / "vcpkg-installed" / arguments.triplet / "share"
    dependencies = {}
    for name, record in sorted(packages.items()):
        recipe = next((directory / name for directory in recipe_sources if (directory / name).is_dir()), None)
        if recipe is None:
            raise ValueError(f"No pinned recipe for installed dependency {name}")
        shutil.copytree(recipe, evidence / name, dirs_exist_ok=True)
        manifest = read_json(recipe / "vcpkg.json")
        version = resolved_version(record)
        if name in lock["redistributionSources"] and lock["redistributionSources"][name]["version"] != version:
            raise ValueError(f"Redistribution source lock needs a new entry for {name} {version}")
        sbom = share / name / "vcpkg.spdx.json"
        if sbom.is_file():
            shutil.copy2(sbom, evidence / name / "vcpkg.spdx.json")
        location = manifest.get("homepage", "NOASSERTION")
        if not re.match(r"^(?:https?|git)://[^\s]+$", location):
            location = "NOASSERTION"
        ref = info["repositoryCommit"] if recipe.parent == recipe_sources[0] else lock["vcpkg"]["commit"]
        dependencies[name] = {"version": version, "features": record["Features"], "recipeCommit": ref}
        if recipe.parent == recipe_sources[0]:
            dependencies[name]["overlayPatches"] = {
                patch.name: sha256(patch) for patch in sorted(recipe.glob("*.patch"))
            }
        entries.append(package_entry(prefix + name, name, version, location,
                                     manifest.get("license") or ("LGPL-2.1-or-later" if name == "ffmpeg" else "NOASSERTION"),
                                     sourceInfo=f"vcpkg recipe at {ref}"))
        relationships.append({"spdxElementId": app, "relationshipType": "DEPENDS_ON", "relatedSpdxElement": prefix + name})
        for item in record.get("Depends", "").split(","):
            child = re.match(r"\s*([a-z0-9-]+)", item)
            if child and child[1] in packages:
                relationships.append({"spdxElementId": prefix + name, "relationshipType": "DEPENDS_ON",
                                      "relatedSpdxElement": prefix + child[1]})

    if mode != "static":
        extras = {
            "webview": (lock["webview"]["commit"], lock["webview"]["url"], "MIT"),
            "webview2-sdk": (lock["webview2"]["version"], lock["webview2"]["url"], "NOASSERTION"),
        }
        for name, (version, location, license_code) in extras.items():
            dependencies[name] = {"version": version, "source": location}
            entries.append(package_entry(prefix + name, name, version, location, license_code))
            relationships.append({"spdxElementId": app, "relationshipType": "DEPENDS_ON", "relatedSpdxElement": prefix + name})
        runtime = info["toolchain"]["vcTools"]
        entries.append(package_entry(prefix + "MSVC-CRT", "Microsoft Visual C++ Redistributable", runtime,
                                     "https://learn.microsoft.com/en-us/cpp/windows/distributing-software-using-visual-cpp"))
        relationships.append({"spdxElementId": app, "relationshipType": "DEPENDS_ON", "relatedSpdxElement": prefix + "MSVC-CRT"})

    files = []
    for file in sorted((root / "package").iterdir()):
        if file.suffix.lower() not in {".dll", ".exe"}:
            continue
        fid = prefix + "file-" + re.sub(r"[^a-zA-Z0-9.-]", "-", file.name.lower())
        files.append({"SPDXID": fid, "fileName": "./" + file.name,
                      "checksums": [{"algorithm": "SHA256", "checksumValue": sha256(file)}],
                      "licenseConcluded": "NOASSERTION", "copyrightText": "NOASSERTION"})
        relationships.append({"spdxElementId": app, "relationshipType": "DISTRIBUTION_ARTIFACT",
                              "relatedSpdxElement": fid})

    now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    sbom = {
        "spdxVersion": "SPDX-2.3", "dataLicense": "CC0-1.0", "SPDXID": "SPDXRef-DOCUMENT",
        "name": f"FreeRDP Windows x64 {info['version']} {mode}",
        "documentNamespace": namespace,
        "creationInfo": {"creators": ["Tool: FreeRDP-Windows-Build"], "created": now},
        "packages": entries, "files": files, "relationships": relationships,
    }
    info["dependencies"] = dependencies
    info["packageFiles"] = {file["fileName"][2:]: file["checksums"][0]["checksumValue"] for file in files}
    write_json(root / "dist" / "sbom.spdx.json", sbom)
    write_json(root / "dist" / "build-info.json", info)


if __name__ == "__main__":
    main()
