#!/usr/bin/env bash
# Required check: installable SKILL.md copies must match, YAML must parse, installers stay pinned.
# Stdlib Python only; no network.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import re
import sys
from pathlib import Path

errors: list[str] = []


def err(msg: str) -> None:
    errors.append(msg)


ROOT = Path(".")
ROOT_SKILL = ROOT / "SKILL.md"
NESTED_SKILL = ROOT / "skills/cashout/SKILL.md"
PATH_SKILL = ROOT / "cashout/SKILL.md"
README = ROOT / "README.md"
PIN_RE = re.compile(r"^npm install @zkp2p/cash@(\d+\.\d+\.\d+) viem$", re.M)
UNPINNED_SDK_RE = re.compile(r"^npm install @zkp2p/cash( viem)?\s*$", re.M)
SKILLS_PIN_RE = re.compile(r"skills@(\d+\.\d+\.\d+)")
UNPINNED_NPX_RE = re.compile(r"\bnpx skills\b")


def load(path: Path) -> str:
    if not path.is_file():
        err(f"{path}: missing")
        return ""
    return path.read_text(encoding="utf-8")


def parse_quoted(raw: str, path: str, key: str) -> str | None:
    if len(raw) < 2:
        err(f"{path}: {key} must be a quoted YAML scalar")
        return None
    quote = raw[0]
    if quote not in "'\"" or raw[-1] != quote:
        err(f"{path}: {key} must be a quoted YAML scalar")
        return None
    inner = raw[1:-1]
    if quote == "'":
        if "'" in inner.replace("''", ""):
            err(f"{path}: {key} has an unescaped single quote")
            return None
        return inner.replace("''", "'")
    out: list[str] = []
    i = 0
    while i < len(inner):
        ch = inner[i]
        if ch != "\\":
            out.append(ch)
            i += 1
            continue
        if i + 1 >= len(inner):
            err(f"{path}: {key} has a dangling escape")
            return None
        nxt = inner[i + 1]
        escapes = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\"}
        if nxt not in escapes:
            err(f"{path}: {key} has an unsupported escape \\{nxt}")
            return None
        out.append(escapes[nxt])
        i += 2
    return "".join(out)


def parse_frontmatter(path: Path, text: str) -> dict[str, str]:
    if not text.startswith("---\n"):
        err(f"{path}: missing YAML frontmatter")
        return {}
    end = text.find("\n---\n", 4)
    if end < 0:
        err(f"{path}: unterminated YAML frontmatter")
        return {}
    data: dict[str, str] = {}
    for i, line in enumerate(text[4:end].splitlines(), start=1):
        if not line.strip():
            continue
        match = re.match(r"^([A-Za-z0-9_-]+):\s*(.*)$", line)
        if not match:
            err(f"{path}: invalid frontmatter line {i}: {line!r}")
            continue
        key, raw = match.group(1), match.group(2).strip()
        if key == "description":
            value = parse_quoted(raw, str(path), key)
            if value is None:
                continue
            if len(value) > 1024:
                err(f"{path}: description is {len(value)} chars (limit 1024)")
            data[key] = value
            continue
        if raw.startswith(("'", '"')):
            value = parse_quoted(raw, str(path), key)
            if value is None:
                continue
            data[key] = value
            continue
        if re.search(r"[:{}[\]]", raw):
            err(
                f"{path}: {key} is unquoted YAML and contains flow-mapping characters"
            )
            continue
        data[key] = raw
    return data


def sdk_pin(path: Path, text: str) -> str | None:
    pins = PIN_RE.findall(text)
    if UNPINNED_SDK_RE.search(text):
        err(f"{path}: unpinned npm install @zkp2p/cash")
    if not pins:
        err(f"{path}: missing pinned npm install @zkp2p/cash@<version> viem")
        return None
    unique = set(pins)
    if len(unique) != 1:
        err(f"{path}: conflicting SDK pins {sorted(unique)}")
        return None
    return next(iter(unique))


root_text = load(ROOT_SKILL)
nested_text = load(NESTED_SKILL)
path_text = load(PATH_SKILL)
readme_text = load(README)

copies = {
    "SKILL.md": root_text,
    "skills/cashout/SKILL.md": nested_text,
    "cashout/SKILL.md": path_text,
}
present = {k: v for k, v in copies.items() if v}
if len(present) >= 2:
    bodies = list(present.values())
    if any(b != bodies[0] for b in bodies[1:]):
        err("SKILL.md copies must be identical: " + ", ".join(present))

if nested_text:
    fm = parse_frontmatter(NESTED_SKILL, nested_text)
    name = fm.get("name")
    if name != "cashout":
        err(f"{NESTED_SKILL}: name {name!r} must be 'cashout'")
    if not fm.get("description"):
        err(f"{NESTED_SKILL}: missing description")

if root_text:
    parse_frontmatter(ROOT_SKILL, root_text)

    # The error table is the installed support surface. A correct instruction in
    # the wrong row could send a user with a chain mismatch to fund a wallet.
    table = re.search(r"^## Errors\s*$(.*?)(?=^## |\Z)", root_text, re.M | re.S)
    rows = re.findall(
        r"^\|\s*`([A-Z_]+)`\s*\|([^|]*)\|([^|]*)\|\s*$",
        table[1] if table else "",
        re.M,
    )
    for code in ("INSUFFICIENT_TOKEN_BALANCE", "SIGNER_CHAIN_MISMATCH"):
        matches = [(cause.strip(), action.strip()) for key, cause, action in rows if key == code]
        if len(matches) != 1:
            err(f"{ROOT_SKILL}: expected one recovery row for {code}")
            continue
        cause, action = matches[0]
        if code == "INSUFFICIENT_TOKEN_BALANCE":
            urls = re.findall(r"https?://[^\s)<>]+", action)
            if not all(re.search(rf"\b{word}\b", cause) for word in ("USDC", "Base")) or urls != ["https://usdctofiat.xyz/bridge"]:
                err(f"{ROOT_SKILL}: {code} must identify Base USDC and the official bridge")
        elif not re.search(r"\bswitch\b.*\bto (?:the )?Base\b", action, re.I) or "://" in action:
            err(f"{ROOT_SKILL}: {code} must direct the user to switch to Base")

skill_pin = sdk_pin(NESTED_SKILL, nested_text) if nested_text else None
if root_text:
    sdk_pin(ROOT_SKILL, root_text)
if path_text:
    parse_frontmatter(PATH_SKILL, path_text)
    sdk_pin(PATH_SKILL, path_text)

if readme_text:
    if UNPINNED_NPX_RE.search(readme_text):
        err("README.md: unpinned npx skills installer")
    if not SKILLS_PIN_RE.search(readme_text):
        err("README.md: missing pinned skills@<version>")
    readme_pin = sdk_pin(README, readme_text)
    if skill_pin and readme_pin and skill_pin != readme_pin:
        err(
            f"README.md SDK pin @{readme_pin} does not match SKILL.md pin @{skill_pin}"
        )

if errors:
    print("\n".join(errors))
    print(f"{len(errors)} problem(s)")
    sys.exit(1)

print(
    f"ok: SKILL.md copies identical; SDK pin @zkp2p/cash@{skill_pin}; "
    "YAML frontmatter quoted; README installer pinned"
)
PY
