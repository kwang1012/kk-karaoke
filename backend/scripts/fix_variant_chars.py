"""Find (and optionally fix) lyrics where an old Simplified->Traditional pass left wrong variants:
纔 for 才, 喫 for 吃 (OpenCC's plain s2t) and 幹 for 乾 in 干杯 / "not dry yet" (OpenCC's phrase table).

  uv run python scripts/fix_variant_chars.py          # report only
  uv run python scripts/fix_variant_chars.py --fix    # rewrite the files in place

Single characters are fixed in .lrc, .words.json and .meta.json (word-level timings); the 幹->乾
phrase fixes are line-based, so they apply to .lrc only. Everything else, including hand edits, is kept.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from services.downloader import _GAN_FIXES  # noqa: E402
from utils import LYRICS_DIR  # noqa: E402

CHARS = {"纔": "才", "喫": "吃"}


def main() -> None:
    fix = "--fix" in sys.argv
    files = changed = 0
    for path in sorted(Path(LYRICS_DIR).iterdir()):
        name = path.name
        if not name.endswith((".lrc", ".words.json", ".meta.json")):
            continue
        files += 1
        text = out = path.read_text(encoding="utf-8")
        counts = {bad: text.count(bad) for bad in CHARS if bad in text}
        for bad, good in CHARS.items():
            out = out.replace(bad, good)
        if name.endswith(".lrc"):
            for pattern, repl in _GAN_FIXES:
                out, n = pattern.subn(repl, out)
                if n:
                    counts[pattern.pattern] = n
        if not counts:
            continue
        changed += 1
        print(f"{name}: " + ", ".join(f"{k}x{v}" for k, v in counts.items()))
        if fix:
            path.write_text(out, encoding="utf-8")
    verb = "fixed" if fix else "affected"
    print(f"\n{changed} of {files} lyric files {verb}." + ("" if fix or not changed else " Re-run with --fix to rewrite them."))


if __name__ == "__main__":
    main()
