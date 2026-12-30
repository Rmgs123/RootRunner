"""Собирает установщик Windows из готового архива программы: в нём ровно те же файлы.
python installer/build.py RootRunner-1.2.3-windows-x86_64.zip --nsis путь/к/makensis.exe
Нужен NSIS 3.04 или новее, https://nsis.sourceforge.io. Без --nsis берётся ROOTRUNNER_NSIS или makensis из PATH."""

import argparse
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess as sp
import sys
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
SAFE = re.compile(r"[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)*")


def find(given):
    found = given or os.environ.get("ROOTRUNNER_NSIS") or shutil.which("makensis")
    if not found or not Path(found).is_file():
        raise SystemExit("Не найден makensis.exe. Укажите путь: --nsis или переменная ROOTRUNNER_NSIS")
    return Path(found).resolve()


def unpack(archive, payload):
    """Файлы архива без внешней папки. Имена попадут в сценарий установщика, поэтому только простые."""
    names, size = [], 0
    with zipfile.ZipFile(archive) as pack:
        for info in pack.infolist():
            if info.is_dir():
                continue
            name = info.filename.removeprefix("RootRunner/")
            if name == info.filename or not SAFE.fullmatch(name) or ".." in PurePosixPath(name).parts:
                raise SystemExit(f"Неожиданное имя в архиве: {info.filename}")
            place = payload / name
            place.parent.mkdir(parents=True, exist_ok=True)
            with pack.open(info) as source, place.open("wb") as target:
                shutil.copyfileobj(source, target)
            names.append(name.replace("/", "\\"))
            size += info.file_size
    for need in ("RootRunner.exe", "RootRunner.pck", "rootrunner.dll", "rootrunner-connect.exe"):
        if need not in names:
            raise SystemExit(f"В архиве нет {need}")
    names.append("files.txt")
    (payload / "files.txt").write_bytes("".join(f"{n}\r\n" for n in names).encode("ascii"))
    return names, size


def lists(names):
    """Удаление и замена идут по точному списку: чужие файлы в папке программы не трогаются."""
    folders = sorted({str(p).replace("/", "\\") for n in names for p in PurePosixPath(n.replace("\\", "/")).parents if str(p) != "."})
    out = []
    for title, items in (("EachFile", names), ("EachFolder", ["."] + folders), ("EachFolderBack", folders[::-1])):
        out += [f"!macro {title} DO", *(f'  !insertmacro ${{DO}} "{item}"' for item in items), "!macroend", ""]
    return "\n".join(out)


def build(archive, nsis=None, out=None, name="RootRunner"):
    archive = Path(archive).resolve()
    found = re.fullmatch(r"RootRunner-(\d+\.\d+\.\d+)-windows-x86_64\.zip", archive.name)
    if not found:
        raise SystemExit(f"Не похоже на архив программы: {archive.name}")
    made = Path(out).resolve() if out else archive.with_name(archive.stem + "-setup.exe")
    made.unlink(missing_ok=True)
    with tempfile.TemporaryDirectory(prefix="rootrunner-setup-") as folder:
        work = Path(folder).resolve()
        names, size = unpack(archive, work / "payload")
        (work / "files.nsh").write_text(lists(names), encoding="ascii", newline="\n")
        defines = dict(NAME=name, VERSION=found.group(1), OUT=made, WORK=work,
                       KILOBYTES=size // 1024, MEGABYTES=round(size / 10**6))
        command = [find(nsis), "/V2", "/INPUTCHARSET", "UTF8", "/WX", *(f"/D{k}={v}" for k, v in defines.items())]
        command += ["/XUnicode true", HERE / "setup.nsi"]
        done = sp.run([str(c) for c in command], cwd=HERE, stdout=sp.PIPE, stderr=sp.STDOUT, encoding="utf-8", errors="replace")
        if done.returncode or not made.is_file():
            raise SystemExit("Установщик не собрался\n" + done.stdout[-3000:])
    return made


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--nsis", type=Path, help="путь к makensis.exe")
    parser.add_argument("--out", type=Path, help="куда записать установщик")
    args = parser.parse_args()
    made = build(args.archive, args.nsis, args.out)
    print(f"{made.stat().st_size / 2**20:.2f} МиБ  {made}")


if __name__ == "__main__":
    sys.stdout.reconfigure(errors="replace")
    main()
