"""Resolve verified FreeRDP releases and publish tested assets through GitHub REST."""
import argparse
import hashlib
import json
import os
import re
import shutil
import urllib.error
import urllib.parse
import urllib.request
from contextlib import nullcontext
from pathlib import Path

from metadata import read_json, write_json, sha256

API = "https://api.github.com"
UPSTREAM = "/repos/FreeRDP/FreeRDP"
TAG = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")
SHA = re.compile(r"[0-9a-f]{40}")
ROOT = Path(__file__).resolve().parent.parent


def request(path, *, method="GET", payload=None, file=None, missing=False):
    url = API + path if path.startswith("/") else path
    if urllib.parse.urlsplit(url).hostname not in {"api.github.com", "uploads.github.com"}:
        raise ValueError(f"Unexpected GitHub API host: {url}")
    headers = {"Accept": "application/vnd.github+json", "User-Agent": "FreeRDP-Windows-Build",
               "X-GitHub-Api-Version": "2022-11-28"}
    if os.environ.get("GH_TOKEN"):
        headers["Authorization"] = f"Bearer {os.environ['GH_TOKEN']}"
    if file is not None:
        headers["Content-Type"] = "application/octet-stream"
        headers["Content-Length"] = str(file.stat().st_size)
    with file.open("rb") if file is not None else nullcontext(None) as stream:
        if payload is not None:
            headers["Content-Type"] = "application/json"
            stream = json.dumps(payload).encode()
        try:
            with urllib.request.urlopen(urllib.request.Request(url, stream, headers, method=method), timeout=180) as response:
                content = response.read()
                return json.loads(content) if content else None
        except urllib.error.HTTPError as error:
            if missing and error.code == 404:
                return None
            message = error.read(8192).decode("utf-8", "replace")
            raise RuntimeError(f"GitHub API {method} {urlsplit_path(url)} returned {error.code}: {message}") from error


def urlsplit_path(url):
    return urllib.parse.urlsplit(url).path


def semver(tag):
    return tuple(map(int, tag.split(".")))


def is_ancestor(base, commitish):
    if base == commitish:
        return True
    comparison = request(f"{UPSTREAM}/compare/{base}...{commitish}?per_page=1")
    return comparison["merge_base_commit"]["sha"] == base and comparison["status"] in {"ahead", "identical"}


def resolve_tag(tag, locked):
    if not TAG.fullmatch(tag) or semver(tag) < semver(locked["tag"]):
        raise ValueError(f"Use an official stable FreeRDP version >= {locked['tag']}.")
    release = request(f"{UPSTREAM}/releases/tags/{tag}")
    if release["draft"] or release["prerelease"] or release["tag_name"] != tag:
        raise ValueError(f"FreeRDP {tag} is not a published stable release.")
    ref = request(f"{UPSTREAM}/git/ref/tags/{tag}")["object"]
    if ref["type"] != "tag":
        raise ValueError(f"Expected an annotated release tag for {tag}.")
    tag_object = request(f"{UPSTREAM}/git/tags/{ref['sha']}")
    if not tag_object["verification"]["verified"] or tag_object["object"]["type"] != "commit":
        raise ValueError(f"GitHub did not verify the signature on official tag {tag}.")
    commit = tag_object["object"]["sha"]
    if tag == locked["tag"] and (commit != locked["commit"] or ref["sha"] != locked["tagObject"]):
        raise ValueError("The official tag has changed since the build lock was reviewed.")
    if not is_ancestor(locked["commit"], commit):
        raise ValueError("The release does not descend from the reviewed FreeRDP baseline.")
    return tag, ref["sha"], commit, "GitHub verified annotated tag"


def target_repo():
    slug = os.environ["GITHUB_REPOSITORY"]
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", slug):
        raise ValueError("Invalid GitHub repository")
    return "/repos/" + slug


def release_at(tag):
    release = request(f"{target_repo()}/releases/tags/{tag}", missing=True)
    if release and not release["draft"]:
        return release
    return None


def outputs(values):
    for key, value in values.items():
        text = json.dumps(value, separators=(",", ":")) if isinstance(value, (list, bool)) else str(value)
        if "\n" in text or "\r" in text:
            raise ValueError(f"Unexpected multiline output: {key}")
        with Path(os.environ["GITHUB_OUTPUT"]).open("a", encoding="utf-8") as stream:
            print(f"{key}={text}", file=stream)
        print(f"{key}={text}")


def plan():
    lock = read_json(ROOT / "config" / "versions.json")["freerdp"]
    scheduled = os.environ.get("CHECK_LATEST") == "true"
    event = os.environ.get("GITHUB_EVENT_NAME")
    mode = os.environ.get("REQUESTED_MODES") or "all"
    requested_publish = os.environ.get("REQUESTED_PUBLISH") == "true"
    requested = os.environ.get("REQUESTED_SOURCE") or lock["tag"]
    if scheduled:
        release = request(f"{UPSTREAM}/releases/latest")
        requested = release["tag_name"]
        if not TAG.fullmatch(requested) or release["prerelease"] or release["draft"]:
            raise ValueError("The upstream Latest response did not identify a stable release.")

    historical = lock["historicalArtifacts"].get(requested)
    if historical:
        if scheduled or event != "workflow_dispatch" or requested_publish:
            raise ValueError(f"FreeRDP {requested} is available only as a manually requested CI artifact.")
        if mode == "experimental":
            raise ValueError(f"FreeRDP {requested} uses the historical Static and Portable configurations.")
        tag, tag_object, commit, signature = resolve_tag(requested, {**historical, "tag": requested})
        stable_tag = experimental_tag = ""
    elif TAG.fullmatch(requested):
        tag, tag_object, commit, signature = resolve_tag(requested, lock)
        stable_tag = f"freerdp-{tag}"
        experimental_tag = f"{stable_tag}-experimental"
    elif requested == lock["developmentBranch"] or SHA.fullmatch(requested):
        branch = lock["developmentBranch"]
        commit = requested if SHA.fullmatch(requested) else request(f"{UPSTREAM}/git/ref/heads/{branch}")["object"]["sha"]
        if not is_ancestor(commit, branch):
            raise ValueError("The commit is not an ancestor of the official development branch.")
        if not is_ancestor(lock["commit"], commit):
            raise ValueError("The commit predates the supported upstream baseline.")
        tag, tag_object, stable_tag = "", "", ""
        experimental_tag = f"freerdp-commit-{commit[:12]}-experimental"
        verification = request(f"{UPSTREAM}/git/commits/{commit}")["verification"]
        signature = "GitHub verified commit" if verification["verified"] else "Official branch ancestry only"
    else:
        raise ValueError("Select an official stable version, the upstream development branch or a full commit SHA.")

    stable = {"all": ["static", "portable"], "stable": ["static", "portable"],
              "static": ["static"], "portable": ["portable"], "experimental": []}[mode]
    experiment = not historical and mode in {"all", "experimental"}
    trusted = os.environ.get("GITHUB_REF") == "refs/heads/main" and event != "pull_request"
    publish = not historical and trusted and (scheduled or requested_publish or event == "push")

    attempt = ""
    if scheduled:
        if release_at(stable_tag):
            stable = []
        if release_at(experimental_tag):
            experiment = False
        attempt = f"upstream-{tag}-{os.environ['GITHUB_SHA']}"
        previous = request(f"{target_repo()}/actions/artifacts?{urllib.parse.urlencode({'name': attempt, 'per_page': 10})}")
        if any(not item["expired"] for item in previous["artifacts"]):
            print("This tag was already scheduled for this build configuration. Manual dispatch can retry.")
            stable, experiment = [], False
        if not stable and not experiment:
            attempt = ""
        else:
            (Path(os.environ["RUNNER_TEMP"]) / "upstream-attempt.txt").write_text(
                f"{tag}\n{commit}\n{os.environ['GITHUB_SHA']}\n", encoding="utf-8"
            )

    outputs({"tag": tag, "tag_object": tag_object, "commit": commit, "signature": signature,
             "stable_modes": stable, "experimental": experiment, "stable_tag": stable_tag,
             "experimental_tag": experimental_tag, "attempt": attempt,
             "publish_stable": publish and bool(tag) and len(stable) == 2,
             "publish_experimental": publish and experiment})


def assemble(channel, artifact_root, destination, release_tag, commit):
    modes = ["static", "portable"] if channel == "stable" else ["experimental"]
    destination.mkdir(parents=True, exist_ok=True)
    contexts, sboms, clean_reports = {}, [], {}
    for mode in modes:
        directory = artifact_root / f"client-{mode}"
        context = read_json(directory / "build-info.json")
        clean = read_json(artifact_root / f"verified-{mode}" / f"clean-{mode}.json")
        if (context["mode"] != mode or context["freerdp"]["commit"] != commit
                or context["repositoryCommit"] != os.environ["GITHUB_SHA"]
                or clean["mode"] != mode or not clean["testedOnFreshRunner"]):
            raise ValueError(f"Release input validation failed for {mode}")
        expected_clients = context["tests"]["startup"]
        for name, details in expected_clients.items():
            if clean["clients"][name]["sha256"] != details["sha256"]:
                raise ValueError(f"Clean-runner report mismatch for {name}")
        zip_name = f"freerdp-{context['version']}-windows-x64-{mode}.zip"
        assets = [zip_name, f"{zip_name[:-4]}-source.zip", f"buildconfig-{mode}.json"]
        if mode == "static":
            assets.extend(f"{name}-{context['version']}-windows-x64-static.exe" for name in expected_clients)
        for asset in assets:
            path = directory / asset
            if sha256(path) != context["sha256"][asset]:
                raise ValueError(f"Asset changed after verification: {asset}")
            shutil.copy2(path, destination / asset)
        report_asset = f"clean-{mode}.json"
        shutil.copy2(artifact_root / f"verified-{mode}" / report_asset, destination / report_asset)
        clean_reports[mode] = report_asset
        sbom_file = directory / "sbom.spdx.json"
        if sha256(sbom_file) != context["sha256"]["sbom.spdx.json"]:
            raise ValueError(f"SBOM checksum mismatch for {mode}")
        sboms.append(read_json(sbom_file))
        contexts[mode] = context

    scope = "https://github.com/" + os.environ["GITHUB_REPOSITORY"]
    combined = {
        **sboms[0], "name": release_tag,
        "documentNamespace": f"{scope}/releases/tag/{release_tag}/spdx/{os.environ['GITHUB_RUN_ID']}",
    }
    for field in ("packages", "files", "relationships"):
        combined[field] = [entry for document in sboms for entry in document[field]]
    write_json(destination / "sbom.spdx.json", combined)
    hashes = {file.name: sha256(file) for file in sorted(destination.iterdir()) if file.is_file()}
    write_json(destination / "build-info.json", {
        "releaseTag": release_tag, "freerdp": contexts[modes[0]]["freerdp"],
        "repositoryCommit": os.environ["GITHUB_SHA"], "run": contexts[modes[0]]["githubActionsRun"],
        "attestation": os.environ.get("ATTESTATION_STATUS", "not generated"),
        "builds": contexts, "freshRunnerReports": clean_reports, "sha256": hashes,
    })
    hashes["build-info.json"] = sha256(destination / "build-info.json")
    (destination / "SHA256SUMS.txt").write_text(
        "".join(f"{value}  {name}\n" for name, value in sorted(hashes.items())), encoding="ascii")


def publish(channel, folder, tag, commit):
    repo = target_repo()
    if os.environ["GITHUB_REF"] != "refs/heads/main" or os.environ["GITHUB_EVENT_NAME"] == "pull_request":
        raise ValueError("Publication requires a trusted main-branch workflow.")
    if release_at(tag):
        print(f"Release {tag} already exists. Leaving it intact.")
        return

    sha = os.environ["GITHUB_SHA"]
    existing_tag = request(f"{repo}/git/ref/tags/{tag}", missing=True)
    if existing_tag and (existing_tag["object"]["type"] != "commit" or existing_tag["object"]["sha"] != sha):
        raise ValueError(f"Pre-existing tag {tag} does not identify this build commit")
    checksums = hashlib.sha256((folder / "SHA256SUMS.txt").read_bytes()).hexdigest()
    marker = f"<!-- freerdp-build:{sha}:{checksums} -->"
    run_url = f"https://github.com/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{os.environ['GITHUB_RUN_ID']}"
    drafts = request(f"{repo}/releases?per_page=100")
    draft = next((item for item in drafts if item["tag_name"] == tag and item["draft"]), None)
    if draft and marker not in (draft["body"] or ""):
        raise ValueError(f"Release {tag} has a different draft. Its assets were left intact.")
    if draft is None:
        body = (
            f"FreeRDP official source commit `{commit}`.\n\n"
            f"[Build and verification logs]({run_url})\n\n"
            "Use the client ZIP for installation-free use. The matching source ZIP includes "
            "material for the LGPL libraries, including FFmpeg. Static clients include relinking material. "
            "See the build reports for compiled features, local tests, and features requiring a remote session.\n\n"
            + marker
        )
        draft = request(f"{repo}/releases", method="POST", payload={
            "tag_name": tag, "target_commitish": sha, "name": tag, "body": body,
            "draft": True, "prerelease": channel == "experimental", "make_latest": "false",
        })
    release_id = draft["id"]
    existing_assets = {asset["name"]: asset for asset in request(f"{repo}/releases/{release_id}/assets?per_page=100")}
    upload_url = draft["upload_url"].split("{", 1)[0]
    for file in sorted(folder.iterdir()):
        if not file.is_file():
            continue
        digest = f"sha256:{sha256(file)}"
        if file.name in existing_assets:
            if existing_assets[file.name].get("digest") == digest:
                continue
            raise ValueError(f"An existing draft asset has different content: {file.name}")
        asset = request(upload_url + "?" + urllib.parse.urlencode({"name": file.name}), method="POST", file=file)
        if asset.get("digest") != digest or asset["state"] != "uploaded":
            raise ValueError(f"GitHub did not confirm the uploaded hash for {file.name}")
    latest = "false"
    if channel == "stable":
        previous = request(f"{repo}/releases/latest", missing=True)
        old_tag = previous["tag_name"].removeprefix("freerdp-") if previous else ""
        if not old_tag or (TAG.fullmatch(old_tag) and semver(tag.removeprefix("freerdp-")) >= semver(old_tag)):
            latest = "true"
    release = request(f"{repo}/releases/{release_id}", method="PATCH", payload={"draft": False, "make_latest": latest})
    print(release["html_url"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("plan")
    for command in ("assemble", "publish"):
        sub = commands.add_parser(command)
        sub.add_argument("--channel", choices=("stable", "experimental"), required=True)
        sub.add_argument("--tag", required=True)
        sub.add_argument("--commit", required=True)
        sub.add_argument("--directory", type=Path, required=True)
        if command == "assemble":
            sub.add_argument("--artifacts", type=Path, required=True)
    args = parser.parse_args()
    if args.command == "plan":
        plan()
    elif not re.fullmatch(r"freerdp-(?:\d+\.\d+\.\d+|commit-[a-f0-9]{12})(?:-experimental)?", args.tag) or not SHA.fullmatch(args.commit):
        raise ValueError("Invalid planned release tag or commit")
    elif args.command == "assemble":
        assemble(args.channel, args.artifacts, args.directory, args.tag, args.commit)
    else:
        publish(args.channel, args.directory, args.tag, args.commit)


if __name__ == "__main__":
    main()
