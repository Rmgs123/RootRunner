"""Собирает библиотеку клиента и кладёт её в client/bin. Запуск из любого места: python bridge/build.py
С ключом --app и путём к Godot собирает ещё и готовую программу в dist/RootRunner."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess as sp
import sys

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "client/bin"
NAME = "rootrunner.dll" if sys.platform == "win32" else "librootrunner.so"
SYSTEM = "windows" if sys.platform == "win32" else "linux"
# Файл создаётся вместе с библиотекой: без сборки Godot не ищет её и не сообщает об ошибках.
ABOUT = f"""[configuration]
entry_symbol = "gdext_rust_init"
compatibility_minimum = "4.8"
reloadable = false

[libraries]
{SYSTEM}.x86_64 = "res://bin/{NAME}"
"""


def flags():
    """Библиотека не должна зависеть от Visual C++ на чужом компьютере и хранить пути этого."""
    cargo = Path(os.environ.get("CARGO_HOME") or Path.home() / ".cargo")
    options = [f"--remap-path-prefix={cargo}=cargo", f"--remap-path-prefix={ROOT}=."]
    if sys.platform == "win32":
        options += ["-Ctarget-feature=+crt-static"]
    return "\x1f".join(options)


def app(godot):
    """Папка, которую можно перенести на другой компьютер: движок, сцена и библиотека."""
    out = ROOT / "dist/RootRunner"
    out.mkdir(parents=True, exist_ok=True)
    exe = out / "RootRunner.exe"
    for old in (exe, out / "RootRunner.pck", out / NAME):
        old.unlink(missing_ok=True)
    # Без этого новые файлы не попадут в список ресурсов.
    base = [str(godot), "--headless", "--path", str(ROOT / "client")]
    quiet = dict(stdout=sp.PIPE, stderr=sp.STDOUT, encoding="utf-8", errors="replace")
    sp.run([*base, "--import"], **quiet)
    made = sp.run([*base, "--export-release", "Windows", str(exe)], **quiet)
    if made.returncode or not all((out / name).is_file() for name in (exe.name, "RootRunner.pck", NAME)):
        print(made.stdout[-2000:] + "\nПрограмма не собралась. Нужны шаблоны экспорта той же версии Godot.")
        return 1
    print("Готово: dist/RootRunner/RootRunner.exe")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--debug", action="store_true", help="быстрая сборка без оптимизации")
    parser.add_argument("--app", type=Path, metavar="GODOT", help="собрать программу, путь к Godot 4.8 с шаблонами экспорта")
    parser.add_argument("--offline", action="store_true", help="не обращаться к сети")
    args = parser.parse_args()
    command = ["cargo", "build", "--manifest-path", str(ROOT / "bridge/Cargo.toml"), "--locked"]
    command += [] if args.debug else ["--release"]
    command += ["--offline"] if args.offline else []
    env = os.environ if args.debug else dict(os.environ, CARGO_ENCODED_RUSTFLAGS=flags())
    if sp.run(command, cwd=ROOT, env=env).returncode:
        return 1
    OUT.mkdir(exist_ok=True)
    try:
        target = Path(os.environ.get("CARGO_TARGET_DIR") or ROOT / "bridge/target")
        shutil.copy2(target / ("debug" if args.debug else "release") / NAME, OUT / NAME)
    except PermissionError:
        print("Библиотека занята. Закройте клиент RootRunner и повторите.")
        return 1
    (OUT / "rootrunner.gdextension").write_text(ABOUT, encoding="utf-8", newline="\n")
    print(f"Готово: client/bin/{NAME}")
    return app(args.app.resolve()) if args.app else 0


if __name__ == "__main__":
    sys.stdout.reconfigure(errors="replace")
    sys.exit(main())
