#!/usr/bin/env python3
"""Check the pinned dictionary, its clean rebuild and optional packaged copies."""

import argparse
import hashlib
import sqlite3
import subprocess
import sys
import tempfile
import zipfile
from contextlib import closing
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SHARED = ROOT / "shared"
TABLES = {
    "metadata", "entries", "translations", "examples", "phrase_tokens", "cloze_cards",
    "senses", "sense_translations", "sense_examples", "collocations", "phrasal_expressions",
    "word_families", "lexical_warnings",
}


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def digest(stream):
    value = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        value.update(chunk)
    return value.hexdigest()


def compare(reference, rebuilt):
    with closing(sqlite3.connect(reference.as_uri() + "?mode=ro", uri=True)) as db:
        db.execute("ATTACH ? AS rebuilt", (rebuilt.as_uri() + "?mode=ro",))
        for name in ("main", "rebuilt"):
            require(db.execute(f"PRAGMA {name}.integrity_check").fetchall() == [("ok",)], f"{name} integrity failure")
            require(db.execute(f"PRAGMA {name}.foreign_key_check").fetchone() is None, f"{name} foreign key failure")
        schema = "SELECT type, name, sql FROM {}.sqlite_master ORDER BY type, name"
        objects = db.execute(schema.format("main")).fetchall()
        require(objects == db.execute(schema.format("rebuilt")).fetchall(), "Schema or index mismatch")
        tables = {name for kind, name, _ in objects if kind == "table"}
        require(tables == TABLES, f"Unexpected schema changes: {tables ^ TABLES}")
        for table in sorted(tables):
            query = f'SELECT * FROM {{}}."{table}"'
            if table == "metadata":
                # Build time varies. Windows and macOS use different path separators.
                query = "SELECT key, CASE WHEN key='source' THEN replace(value,char(92),'/') ELSE value END " \
                        "FROM {}.metadata WHERE key != 'built_at'"
            elif table in {"phrase_tokens", "word_families"}:
                # These tables have no primary key. EXCEPT alone ignores duplicates.
                columns = db.execute(f'PRAGMA main.table_info("{table}")').fetchall()
                positions = ", ".join(str(i + 1) for i in range(len(columns)))
                query = f'SELECT *, COUNT(*) FROM {{}}."{table}" GROUP BY {positions}'
            count = db.execute(f'SELECT count(*) FROM "{table}"').fetchone()[0]
            require(count > 0, f"Empty table: {table}")
            for a, b in (("main", "rebuilt"), ("rebuilt", "main")):
                diff = query.format(a) + " EXCEPT " + query.format(b) + " LIMIT 1"
                require(db.execute(diff).fetchone() is None, f"Data mismatch: {table}")
            print(f"{table}: {count:,} rows")
        print(f"Matched {len(tables)} tables and {sum(k == 'index' for k, _, _ in objects)} indexes")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ios-app", type=Path, help="Built TajikDictionary.app")
    parser.add_argument("--android-apk", type=Path, help="Android APK containing assets/dictionary.sqlite")
    args = parser.parse_args()
    pin = subprocess.check_output(["git", "rev-parse", "HEAD:shared"], cwd=ROOT, text=True).strip()
    print("Pinned data", pin, flush=True)
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        archive = root / "source.zip"
        # The builder also writes learn-order files, so run it in an isolated export.
        subprocess.run(["git", "archive", "--format=zip", "-o", archive, pin, "tools", "spec",
                        "data", "dist/dictionary.sqlite"], cwd=SHARED, check=True)
        with zipfile.ZipFile(archive) as package:
            package.extractall(root)
        reference = root / "dist/dictionary.sqlite"
        with reference.open("rb") as stream:
            expected = digest(stream)
        print("Dictionary SHA-256", expected, flush=True)
        copies = [SHARED / "dist/dictionary.sqlite"]
        if args.ios_app:
            copies.append(args.ios_app / "dictionary.sqlite")
        for path in copies:
            with path.open("rb") as stream:
                require(digest(stream) == expected, f"Dictionary differs from pin: {path}")
            print("Matched", path)
        if args.android_apk:
            with zipfile.ZipFile(args.android_apk) as apk, apk.open("assets/dictionary.sqlite") as stream:
                require(digest(stream) == expected, "Android dictionary differs from pin")
            print("Matched", args.android_apk)
        rebuilt = root / "rebuilt.sqlite"
        builder = [sys.executable, "tools/build_dictionary.py"]
        subprocess.run(builder + ["--self-test"], cwd=root, check=True)
        subprocess.run(builder + ["--out", rebuilt], cwd=root, check=True)
        compare(reference, rebuilt)


if __name__ == "__main__":
    main()
