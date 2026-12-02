"""Extract normal MSVC COFF objects and relative linker recipes from the CMake codemodel."""
import argparse
import ctypes
import json
import re
import shutil
import subprocess
from pathlib import Path


def windows_arguments(text):
    count = ctypes.c_int()
    to_argv = ctypes.windll.shell32.CommandLineToArgvW
    to_argv.argtypes = [ctypes.c_wchar_p, ctypes.POINTER(ctypes.c_int)]
    to_argv.restype = ctypes.POINTER(ctypes.c_wchar_p)
    free = ctypes.windll.kernel32.LocalFree
    free.argtypes = [ctypes.c_void_p]
    pointer = to_argv("link " + text, ctypes.byref(count))
    if not pointer:
        raise ctypes.WinError()
    try:
        return [pointer[i] for i in range(1, count.value)]
    finally:
        free(pointer)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("build", "vcpkg_lib", "output", "source"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    build = args.build.resolve()
    vcpkg = args.vcpkg_lib.resolve()
    output = args.output.resolve()
    output.mkdir(parents=True)
    shutil.copy2(args.source / "resources" / "freerdp.manifest", output / "freerdp.manifest")

    api = build / ".cmake" / "api" / "v1" / "reply"
    index = json.loads(max(api.glob("index-*.json")).read_text(encoding="utf-8"))
    codemodel = index["reply"]["codemodel-v2"]["jsonFile"]
    config = json.loads((api / codemodel).read_text(encoding="utf-8"))["configurations"][0]

    def stage_library(argument):
        if not argument.lower().endswith(".lib") or argument.startswith("/"):
            return argument
        path = Path(argument)
        if path.name == argument and (vcpkg / path).is_file():
            path = vcpkg / path
        path = (build / path).resolve()
        for prefix, directory in ((build, "freerdp-libs"), (vcpkg, "vcpkg-libs")):
            if path.is_relative_to(prefix) and path.is_file():
                relative = Path(directory) / path.relative_to(prefix)
                (output / relative.parent).mkdir(parents=True, exist_ok=True)
                shutil.copy2(path, output / relative)
                return str(relative)
        if not Path(argument).parent.parts:
            return argument  # Windows SDK/VC libraries kept in the MSVC LIB search path.
        if path.is_file() and re.search(r"[/\\](?:Windows Kits|MSVC|NETFXSDK)[/\\]", str(path), re.I):
            return path.name
        raise ValueError(f"Unrecognized linker input {argument}")

    names = {"sdl3-freerdp": "sdl-freerdp", "wfreerdp": "wfreerdp"}
    for target in config["targets"]:
        name = target["name"]
        if name not in names:
            continue
        detail = json.loads((api / target["jsonFile"]).read_text(encoding="utf-8"))
        object_root = build / detail["paths"]["build"] / "CMakeFiles" / (name + ".dir")
        objects = []
        for obj in sorted(object_root.rglob("*")):
            if obj.is_file() and obj.suffix.lower() in {".obj", ".res"}:
                relative = Path("objects") / obj.relative_to(build)
                (output / relative.parent).mkdir(parents=True, exist_ok=True)
                shutil.copy2(obj, output / relative)
                objects.append(str(relative))
        if not objects:
            raise ValueError(f"No COFF inputs for {name}")

        # The file API's link flags can include the compiler driver's flags.
        # LINK consumes the already compiled objects and their CRT directives.
        compile_flags = set()
        for group in detail["compileGroups"]:
            for fragment in group.get("compileCommandFragments", []):
                compile_flags.update(windows_arguments(fragment["fragment"]))
        libraries = []
        flags = []
        for fragment in detail["link"]["commandFragments"]:
            options = windows_arguments(fragment["fragment"])
            if fragment["role"] == "libraries":
                libraries.extend(stage_library(option) for option in options)
            if fragment["role"] == "flags":
                flags.extend(
                    option for option in options if option and option not in compile_flags
                    and option.lstrip("/-").upper() not in {"MT", "MTD", "MD", "MDD"}
                    and not option.upper().startswith(("/OUT:", "/PDB:", "/MANIFEST", "/IMPLIB:"))
                )
        flags.extend([
            "/NOLOGO", "/MANIFEST:EMBED", "/MANIFESTINPUT:freerdp.manifest",
            "/LIBPATH:vcpkg-libs", f"/OUT:{names[name]}.exe",
        ])
        for argument in flags + libraries:
            if re.search(r"[a-zA-Z]:[/\\]", argument):
                raise ValueError(f"Link replay must use relative paths: {argument}")
        # Separate lines are valid in a LINK response file and keep it auditable.
        (output / f"{names[name]}.rsp").write_text(
            "\n".join(subprocess.list2cmdline([item]) for item in flags + objects + libraries) + "\n",
            encoding="utf-8",
        )

    if not (output / "sdl-freerdp.rsp").is_file():
        raise ValueError("Missing the SDL3 client link replay")


if __name__ == "__main__":
    main()
