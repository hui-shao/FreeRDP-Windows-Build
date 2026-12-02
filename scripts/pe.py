"""Stage and verify the x64 import closure of the distribution."""
import argparse
import hashlib
import json
import os
import re
import shutil
import struct
from collections import deque
from pathlib import Path

SYSTEM = frozenset("""
advapi32 avrt bcrypt bcryptprimitives cabinet cfgmgr32 comctl32 comdlg32 combase
credui crypt32 cryptbase cryptnet cryptsp d2d1 d3d9 d3d11 d3d12 dbghelp dcomp ddraw dhcpcsvc
dnsapi dsound dwmapi dwrite dxgi dxva2 gdi32 gdi32full hid imm32 iphlpapi kernel32
kernelbase ksuser mf mfcore mfplat mfreadwrite mfsensorgroup mmdevapi mpr msacm32
msasn1 msdmo msimg32 msvcrt ncrypt netapi32 normaliz ntdll ntdsapi ole32 oleacc oleaut32
powrprof propsys psapi resutils rpcrt4 rsaenh secur32 setupapi shcore shell32 shlwapi
sspicli strmiids ucrtbase umpdc user32 userenv usp10 uxtheme version vfw32 wevtapi
winhttp wininet winmm winscard winspool wldap32 ws2_32 wtsapi32
""".split())
MSVC = re.compile(r"(?:vcruntime|msvcp|msvcr|vcomp|concrt|vcamp|vccorlib)\d.*\.dll$")
API_SET = re.compile(r"(?:api|ext)-ms-win-[a-z0-9-]+\.dll$")
MODULE = re.compile(r"[a-z0-9_.+-]+\.(?:dll|drv)$")


def imports(path):
    data = path.read_bytes()
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    if data[:2] != b"MZ" or data[pe:pe + 4] != b"PE\0\0":
        raise ValueError(f"{path} is not a PE image")
    machine, section_count = struct.unpack_from("<HH", data, pe + 4)
    optional_size = struct.unpack_from("<H", data, pe + 20)[0]
    optional = pe + 24
    if machine != 0x8664 or struct.unpack_from("<H", data, optional)[0] != 0x20B:
        raise ValueError(f"{path} is not PE32+ AMD64")
    image_base = struct.unpack_from("<Q", data, optional + 24)[0]
    header_size = struct.unpack_from("<I", data, optional + 60)[0]
    directory_count = struct.unpack_from("<I", data, optional + 108)[0]
    sections = [
        struct.unpack_from("<IIII", data, optional + optional_size + i * 40 + 8)
        for i in range(section_count)
    ]

    def from_rva(rva):
        if 0 < rva < header_size:
            return rva
        for virtual_size, start, raw_size, offset in sections:
            if start <= rva < start + max(virtual_size, raw_size) and rva - start < raw_size:
                return offset + rva - start
        raise ValueError(f"{path}: invalid RVA {rva:#x}")

    def read_table(index, fields, name_index):
        if index >= directory_count:
            return []
        rva, size = struct.unpack_from("<II", data, optional + 112 + 8 * index)
        if not rva or not size:
            return []
        offset = from_rva(rva)
        stride = struct.calcsize(fields)
        modules = []
        for entry in range(offset, offset + size, stride):
            descriptor = struct.unpack_from(fields, data, entry)
            if not any(descriptor):
                return sorted(set(modules))
            name_rva = descriptor[name_index]
            if index == 13 and not descriptor[0] & 1:
                name_rva -= image_base
            start = from_rva(name_rva)
            end = data.index(b"\0", start, min(start + 260, len(data)))
            name = data[start:end].decode("ascii").lower()
            if not MODULE.fullmatch(name):
                raise ValueError(f"{path}: invalid import name {name!r}")
            modules.append(name)
        raise ValueError(f"{path}: unterminated import table {index}")

    return {"imports": read_table(1, "<5I", 3), "delayImports": read_table(13, "<8I", 1)}


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def inventory(paths):
    result = {}
    for path in sorted(set(paths)):
        key = path.name.lower()
        if key in result and digest(result[key]) != digest(path):
            raise SystemExit(f"Runtime filename collision: {result[key]} and {path}")
        result[key] = path
    return result


def walk(folder, roots, providers, static, copy):
    system32 = Path(os.environ["SystemRoot"]) / "System32"
    queue = deque(roots)
    report = {}
    while queue:
        path = queue.popleft()
        key = path.name.lower()
        if key in report:
            continue
        tables = imports(path)
        resolved = {}
        for name in sorted(set(tables["imports"] + tables["delayImports"])):
            if static and (MSVC.fullmatch(name) or name in {"msvcrt.dll", "ucrtbase.dll"}
                           or name.startswith("api-ms-win-crt-")):
                raise SystemExit(f"Static binary imports a shared CRT: {path.name} -> {name}")
            if name in providers and not static:
                origin = providers[name]
                destination = folder / origin.name
                if copy and origin != destination:
                    shutil.copy2(origin, destination)
                resolved[name] = "bundled"
                queue.append(destination)
            elif API_SET.fullmatch(name):
                resolved[name] = "windows-api-set"
            elif name.rsplit(".", 1)[0] in SYSTEM and (system32 / name).is_file():
                resolved[name] = "windows"
            else:
                raise SystemExit(f"Unresolved or non-system import: {path.name} -> {name}")
        report[key] = {**tables, "resolved": resolved, "sha256": digest(path)}
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--mode", choices=("static", "portable", "experimental"), required=True)
    parser.add_argument("--from-dir", action="append", default=[], type=Path)
    parser.add_argument("--dynamic", action="append", default=[])
    parser.add_argument("--sdl-resource", action="append", default=[], type=Path)
    parser.add_argument("--report", required=True, type=Path)
    args = parser.parse_args()

    folder = args.folder.resolve()
    candidates = [p.resolve() for p in folder.glob("*.dll")]
    for source in args.from_dir:
        candidates += [p.resolve() for p in source.glob("*.dll")]
    providers = inventory(candidates)
    roots = list(folder.glob("*.exe"))
    if not roots:
        raise SystemExit("No executable roots in package")
    static = args.mode == "static"
    for name in args.dynamic:
        if static:
            raise SystemExit("A single-file build cannot require a runtime plugin")
        source = providers.get(name.lower())
        if source is None:
            raise SystemExit(f"Required runtime-loaded component is missing: {name}")
        destination = folder / source.name
        if args.from_dir and source != destination:
            shutil.copy2(source, destination)
        roots.append(destination)

    # On the fresh runner the only providers are files from the ZIP.
    report = walk(folder, roots, providers, static, bool(args.from_dir))
    extra = set(p.name.lower() for p in folder.glob("*.dll")) - report.keys()
    if extra:
        raise SystemExit(f"Unexpected files outside the runtime dependency graph: {sorted(extra)}")
    resources = {}
    if args.sdl_resource:
        executable = (folder / "sdl-freerdp.exe").read_bytes()
        for resource in args.sdl_resource:
            data = resource.read_bytes()
            if not data or data not in executable:
                raise SystemExit(f"SDL client is missing an embedded resource: {resource.name}")
            resources[resource.name] = hashlib.sha256(data).hexdigest()
    result = {"files": report, "dynamicRoots": args.dynamic, "embeddedSdlResources": resources}
    args.report.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
