import base64
import ctypes
import fcntl
import hashlib
import lzma
import os
from pathlib import Path, PurePosixPath
import plistlib
import stat
import subprocess
import sys
import tempfile
import zipfile


APP_NAME = "Swift Quit.app"
BUNDLE_ID = "onebadidea.Swift-Quit"
EXECUTABLE = "Contents/MacOS/Swift Quit"
HELPER = "Contents/Library/LoginItems/LaunchAtLoginHelper.app/Contents/MacOS/LaunchAtLoginHelper"
PLIST = "Contents/Info.plist"
UNDO = "Contents/Resources/SwiftQuit-Patch-Undo.zip"
V4_COMMIT = "f5e150c6a23a75ca42fa2d730f0078f6f18e1606"
V3_COMMIT = "6fb5ba0f7e514ff6335aed3cce839eb365289d34"
V2_COMMIT = "4f0f710455fd5f834009a2b856ca2ee9ca613c18"
PATCH_KEY = "SwiftQuitCompatibilityPatch"
CODESIGN = "/usr/bin/codesign"
DITTO = "/usr/bin/ditto"


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read_plist(path):
    return plistlib.loads(path.read_bytes())


def root_attributes(app):
    names = subprocess.check_output(["/usr/bin/xattr", app], text=True).splitlines()
    return {
        name: bytes.fromhex(subprocess.check_output(
            ["/usr/bin/xattr", "-px", name, app], text=True
        ))
        for name in names
    }


def restore_root_attributes(app, metadata):
    app.chmod(metadata["Mode"])
    # macOS manages its per-user access list and may reorder it on a copy.
    # Never write an old access list back to a newly staged application.
    expected = dict(metadata["Attributes"])
    expected.pop("com.apple.macl", None)
    current = root_attributes(app)
    for name, value in expected.items():
        if current.get(name) != value:
            subprocess.run(["/usr/bin/xattr", "-wx", name, value.hex(), app], check=True)
    restored = root_attributes(app)
    restored.pop("com.apple.macl", None)
    if restored != expected:
        raise ValueError("Исходные атрибуты приложения не прошли проверку.")


def bundle_state(app):
    entries = {}
    for path in sorted(app.rglob("*")):
        name = path.relative_to(app).as_posix()
        mode = path.lstat().st_mode
        if stat.S_ISDIR(mode):
            entries[name] = ["directory", stat.S_IMODE(mode)]
        elif stat.S_ISREG(mode):
            entries[name] = [sha(path.read_bytes()), stat.S_IMODE(mode)]
        else:
            raise ValueError(f"В приложении обнаружен неподдерживаемый тип файла: {name}")
    return entries


def contents_match(entries, expected):
    return {path: value[0] for path, value in entries.items()} == expected


def verified_patch(app, info):
    record = info.get(PATCH_KEY)
    if (not isinstance(record, dict) or record.get("Format") != 1
            or record.get("Commit") not in (V2_COMMIT, V3_COMMIT, V4_COMMIT, COMMIT)):
        raise ValueError("В выбранном приложении нет данных для отката этого патча.")
    subprocess.run([CODESIGN, "--verify", "--deep", "--strict", app], check=True)
    return record


def app_is_open(app):
    libproc = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
    libproc.proc_listallpids.argtypes = [ctypes.c_void_p, ctypes.c_int]
    libproc.proc_listallpids.restype = ctypes.c_int
    libproc.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint]
    libproc.proc_pidpath.restype = ctypes.c_int

    estimated = libproc.proc_listallpids(None, 0)
    if estimated <= 0:
        raise ValueError("Не удалось проверить запущенные приложения.")
    pids = (ctypes.c_int * (estimated + 128))()
    count = libproc.proc_listallpids(pids, ctypes.sizeof(pids))
    if not 0 < count < len(pids):
        raise ValueError("Не удалось получить полный список запущенных приложений.")

    executables = {os.fsencode(app / EXECUTABLE), os.fsencode(app / HELPER)}
    path = ctypes.create_string_buffer(4096)
    return any(
        pid > 0 and libproc.proc_pidpath(pid, path, len(path)) > 0
        and path.value in executables
        for pid in pids[:count]
    )


def wait_for_quit(app):
    while app_is_open(app):
        if not sys.stdin.isatty():
            raise ValueError("Сначала завершите выбранный Swift Quit через меню.")
        input("Завершите выбранный Swift Quit через значок в строке меню и нажмите Return. ")


def swap_apps(staged, app):
    rename_swap = ctypes.CDLL(None, use_errno=True).renamex_np
    rename_swap.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename_swap.restype = ctypes.c_int
    if rename_swap(os.fsencode(staged), os.fsencode(app), 0x00000002) != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code), str(app))


def decode_delta(old, blocks):
    chunks = []
    for block in blocks:
        if isinstance(block, bytes):
            chunks.append(block)
        else:
            offset, length = block
            if offset < 0 or length <= 0 or offset + length > len(old):
                raise ValueError("Повреждён блок двоичного патча.")
            chunks.append(old[offset:offset + length])
    return b"".join(chunks)


def apply_delta(app, manifest):
    for name, change in manifest.items():
        path = app / name
        if change is False:
            path.unlink()
            continue
        old = path.read_bytes() if path.exists() else b""
        data = decode_delta(old, change["Blocks"])
        if sha(data) != change["SHA256"]:
            raise ValueError(f"Контрольная сумма результата не совпала: {name}")
        path.write_bytes(data)
        path.chmod(change["Mode"])


def validate_archive(archive):
    with zipfile.ZipFile(archive) as source:
        entries = source.infolist()
        names = {entry.filename for entry in entries}
        if (len(entries) != len(names) or len(entries) > 150
                or sum(entry.file_size for entry in entries) > 24 * 1024 * 1024):
            raise ValueError("Архив исходных файлов повреждён.")
        for entry in entries:
            name = PurePosixPath(entry.filename)
            path = name.parts
            file_type = stat.S_IFMT(entry.external_attr >> 16)
            if (not path or str(name) != entry.filename.rstrip("/")
                    or name.is_absolute() or ".." in path or "\\" in str(name)
                    or file_type not in (0, stat.S_IFDIR, stat.S_IFREG)):
                raise ValueError("Недопустимый путь в архиве исходных файлов.")
            normal = path[0] == APP_NAME
            metadata = (path[0] == "__MACOSX"
                        and (len(path) == 1 or path[1] in (APP_NAME, "._" + APP_NAME)))
            if not (normal or metadata):
                raise ValueError("В архиве исходных файлов обнаружен посторонний путь.")


def restore_archive(archive, directory, snapshot):
    validate_archive(archive)
    directory.mkdir()
    subprocess.run([DITTO, "-x", "-k", archive, directory], check=True)
    original = directory / APP_NAME
    if original.is_symlink() or bundle_state(original) != snapshot:
        raise ValueError("Распакованные исходные файлы или права не прошли проверку.")
    return original


def install(app, work, start, root_metadata, packed, previous=None):
    if os.uname().machine != "arm64":
        raise ValueError("Для этого патча нужен Mac с чипом Apple и Терминал без Rosetta.")
    payload = plistlib.loads(lzma.decompress(base64.b85decode("".join(packed.split()))))
    undo = work / "Original.zip"
    if previous is None:
        subprocess.run([DITTO, "-c", "-k", "--sequesterRsrc", "--keepParent", app, undo], check=True)
        staged = restore_archive(undo, work / "build", start)
        restore_root_attributes(staged, root_metadata)
    else:
        # Apply v5 to the verified original, reusing the prior version's exact undo archive.
        staged = uninstall(app, work, previous)
        saved = previous[PATCH_KEY]
        start = saved["OriginalSnapshot"]
        root_metadata = saved["OriginalRoot"]
    apply_delta(staged, payload["Files"])

    original_zip = undo.read_bytes()
    patched_info = read_plist(staged / PLIST)
    patched_info[PATCH_KEY] = {
        "Format": 1,
        "Commit": COMMIT,
        "SourceChanges": payload["SourceChanges"],
        "FilesChanged": sorted(payload["Files"]),
        "UndoResource": UNDO,
        "UndoSHA256": sha(original_zip),
        "OriginalSnapshot": start,
        "OriginalRoot": root_metadata,
    }
    (staged / PLIST).write_bytes(plistlib.dumps(patched_info, fmt=plistlib.FMT_BINARY))
    (staged / UNDO).write_bytes(original_zip)

    # Finder flags belong to the saved original. A local signature seals the new bundle.
    finder_info = subprocess.run(
        ["/usr/bin/xattr", "-p", "com.apple.FinderInfo", staged],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    if finder_info.returncode == 0:
        subprocess.run(["/usr/bin/xattr", "-d", "com.apple.FinderInfo", staged], check=True)
    subprocess.run(
        [CODESIGN, "--force", "--sign", "-", "--preserve-metadata=entitlements,flags", staged],
        check=True,
    )
    verified_patch(staged, patched_info)
    return staged


def uninstall(app, work, info):
    record = verified_patch(app, info)
    snapshot = record.get("OriginalSnapshot")
    if (record.get("UndoResource") != UNDO or not isinstance(snapshot, dict)
            or not contents_match(snapshot, BASE)):
        raise ValueError("Некорректное описание исходной сборки в данных отката.")
    original_zip = (app / UNDO).read_bytes()
    if sha(original_zip) != record.get("UndoSHA256"):
        raise ValueError("Контрольная сумма архива отката не совпала.")
    undo = work / "Original.zip"
    undo.write_bytes(original_zip)
    original = restore_archive(undo, work / "restore", snapshot)
    restore_root_attributes(original, record["OriginalRoot"])
    return original


PICKER = """
on run argv
    set pickerPrompt to item 1 of argv
    set chosenApp to choose file of type {"com.apple.application-bundle"} with prompt pickerPrompt default location (path to applications folder)
    return POSIX path of chosenApp
end run
"""

ERROR_DIALOG = """
on run argv
    display alert "Swift Quit" message (item 1 of argv) as critical buttons {"OK"} default button 1
end run
"""


def show_error(message):
    try:
        subprocess.run(["/usr/bin/osascript", "-", message], input=ERROR_DIALOG,
                       text=True, capture_output=True)
    except OSError:
        pass


def wrong_name_message(path):
    return f"Выбрано «{path.name}». Выберите приложение «{APP_NAME}»."


def choose_app(operation):
    prompt = ("Выберите Swift Quit.app для установки патча №5 или обновления с №2, №3 или №4."
              if operation == "install"
              else "Выберите Swift Quit.app, из которого нужно удалить патч.")
    while True:
        result = subprocess.run(["/usr/bin/osascript", "-", prompt], input=PICKER,
                                text=True, capture_output=True)
        if result.returncode:
            if "(-128)" in result.stderr:
                return None
            raise ValueError(result.stderr.strip() or "Не удалось открыть окно выбора приложения.")
        target = result.stdout.rstrip("\n")
        if Path(target).name == APP_NAME:
            return target
        show_error(wrong_name_message(Path(target)))


def main(operation, target, packed=None):
    selected = Path(target)
    if selected.name != APP_NAME:
        raise ValueError(wrong_name_message(selected))
    if selected.is_symlink():
        raise ValueError("Операция отменена. Указанный Swift Quit.app является ссылкой.")
    app = selected.parent.resolve(strict=True) / APP_NAME
    if not app.is_dir():
        raise ValueError("Приложение Swift Quit.app не найдено.")
    if sys.platform != "darwin" or os.geteuid() == 0:
        raise ValueError("Запустите команду на Mac из обычной учётной записи, без sudo.")

    parent_fd = os.open(app.parent, os.O_RDONLY | os.O_DIRECTORY)
    try:
        try:
            fcntl.flock(parent_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise ValueError("В этой папке уже выполняется установка или откат.") from error
        initial_stat = app.lstat()
        if not stat.S_ISDIR(initial_stat.st_mode):
            raise ValueError("Приложение Swift Quit.app должно быть обычной папкой.")
        start = bundle_state(app)
        info = read_plist(app / PLIST)
        if info.get("CFBundleIdentifier") != BUNDLE_ID:
            raise ValueError("Операция отменена. Идентификатор приложения отличается от onebadidea.Swift-Quit.")
        if operation == "install" and PATCH_KEY in info:
            record = verified_patch(app, info)
            if record["Commit"] == COMMIT:
                print("Патч №5 уже установлен. Откат по-прежнему доступен.")
                return
        elif operation == "install" and not contents_match(start, BASE):
            raise ValueError("Выберите исходную Swift Quit 1.5. Содержимое выбранной копии отличается от поддерживаемого выпуска.")
        if operation == "uninstall" and PATCH_KEY not in info:
            raise ValueError("В выбранном Swift Quit нет встроенных данных этого патча.")
        wait_for_quit(app)
        with tempfile.TemporaryDirectory(prefix=".SwiftQuit-Patch-", dir=app.parent) as temp:
            work = Path(temp)
            if operation == "install":
                root_metadata = {"Mode": stat.S_IMODE(initial_stat.st_mode),
                                 "Attributes": root_attributes(app)}
                previous = info if PATCH_KEY in info else None
                staged = install(app, work, start, root_metadata, packed, previous)
            else:
                staged = uninstall(app, work, info)
            current_stat = app.lstat()
            if ((current_stat.st_dev, current_stat.st_ino)
                    != (initial_stat.st_dev, initial_stat.st_ino)
                    or bundle_state(app) != start):
                raise ValueError("Приложение изменилось во время операции. Повторите запуск.")
            if app_is_open(app):
                raise ValueError("Swift Quit запустился во время операции. Завершите его и повторите.")
            swap_apps(staged, app)
    finally:
        os.close(parent_fd)
    if operation == "install":
        print(f"Патч №5 установлен. Значок в строке меню — крестик.\n{app}")
    else:
        print(f"Исходные файлы и подпись Swift Quit восстановлены. Значок — галочка.\n{app}")


def cli(packed=None):
    operation, target = sys.argv[1:3]
    graphical = not target
    try:
        if graphical:
            target = choose_app(operation)
            if target is None:
                return 0
        main(operation, target, packed)
    except KeyboardInterrupt:
        print("\nОперация прервана.", file=sys.stderr)
        return 130
    except (OSError, ValueError, EOFError, KeyError, TypeError, AttributeError,
            lzma.LZMAError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        print(f"Swift Quit: {error}", file=sys.stderr)
        if graphical:
            show_error(str(error))
        return 1
    return 0
