#!/usr/bin/env python3
"""Upload the synthesised audio packs to Roblox and record their asset ids.

Run this yourself with your own Open Cloud API key (it is never stored):

    export ROBLOX_OPEN_CLOUD_KEY=...        # key with the asset:write and asset:read permissions
    python3 tools/audio/upload_audio.py --user-id 1234567
    python3 tools/audio/upload_audio.py --group-id 7654321   # group-owned experience

The packs must belong to the same user or group as the experience that
plays them. Each run uploads only packs whose id is still empty in
src/shared/Audio/AudioAssetIds.luau (use --force to upload again).
Uploading three packs uses three of the monthly audio uploads (10 without
ID verification, 100 with it).

Only the Python standard library is used. --dry-run checks the files and
prints what would be uploaded without contacting Roblox.
"""

from __future__ import annotations

import argparse
import getpass
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
IDS_FILE = ROOT / "src" / "shared" / "Audio" / "AudioAssetIds.luau"
BANKS_FILE = ROOT / "src" / "shared" / "Audio" / "AudioBanks.luau"
API = "https://apis.roblox.com/assets/v1"
MAX_SECONDS = 7 * 60  # Roblox audio length limit
MAX_BYTES = 20 * 1024 * 1024

PACK_TITLES = {
    "engines_gasoline": "Engine Workshop - gasoline engines",
    "engines_diesel": "Engine Workshop - diesel engines",
    "effects": "Engine Workshop - turbo, exhaust and workshop effects",
}

HEADER = """--!strict
-- Roblox asset ids of the packed audio files in assets/audio.
--
-- Every sound in the game is synthesised by tools/audio/synth.py; Roblox
-- only plays uploaded audio, so the three packs must be uploaded once to
-- the account or group that owns the experience:
--   python3 tools/audio/upload_audio.py --user-id <id>   (Open Cloud)
-- or upload the .ogg files in Studio (Asset Manager > Bulk Import) and
-- paste the ids below. See docs/AUDIO.md.
--
-- An empty id means "not uploaded yet": the game runs silently (no
-- engine audio) and says so once in the output. Ids are never guessed.
"""


def read_packs() -> dict[str, dict]:
    """Pack names, files and lengths from the generated AudioBanks manifest."""
    text = BANKS_FILE.read_text()
    packs = {}
    for match in re.finditer(
        r"(\w+) = \{ file = \"([^\"]+)\", sampleRate = (\d+), length = ([\d.]+) \}", text
    ):
        name, file, rate, length = match.groups()
        packs[name] = {"file": ROOT / file, "sampleRate": int(rate), "length": float(length)}
    if not packs:
        sys.exit(f"No packs found in {BANKS_FILE}; run tools/audio/synth.py first.")
    return packs


def read_ids() -> dict[str, str]:
    ids = {}
    if IDS_FILE.exists():
        for name, value in re.findall(r"(\w+) = \"(\d*)\"", IDS_FILE.read_text()):
            ids[name] = value
    return ids


def write_ids(ids: dict[str, str], packs: dict[str, dict]) -> None:
    lines = [HEADER, "return {"]
    for name in packs:
        value = ids.get(name, "")
        if value and not value.isdigit():
            raise ValueError(f"asset id for {name} must be digits, got {value!r}")
        lines.append(f'\t{name} = "{value}",')
    lines.append("}")
    IDS_FILE.write_text("\n".join(lines) + "\n")


def multipart(fields: dict[str, tuple[str, bytes, str | None]]) -> tuple[bytes, str]:
    boundary = "----EngineWorkshop" + uuid.uuid4().hex
    body = bytearray()
    for name, (filename, data, content_type) in fields.items():
        body += f"--{boundary}\r\n".encode()
        disposition = f'form-data; name="{name}"'
        if filename:
            disposition += f'; filename="{filename}"'
        body += f"Content-Disposition: {disposition}\r\n".encode()
        if content_type:
            body += f"Content-Type: {content_type}\r\n".encode()
        body += b"\r\n" + data + b"\r\n"
    body += f"--{boundary}--\r\n".encode()
    return bytes(body), f"multipart/form-data; boundary={boundary}"


def call(method: str, url: str, key: str, body: bytes | None = None, content_type: str | None = None) -> dict:
    request = urllib.request.Request(url, data=body, method=method)
    request.add_header("x-api-key", key)
    if content_type:
        request.add_header("Content-Type", content_type)
    try:
        with urllib.request.urlopen(request, timeout=120) as response:
            return json.loads(response.read().decode() or "{}")
    except urllib.error.HTTPError as error:
        detail = error.read().decode(errors="replace")[:600]
        raise RuntimeError(f"{method} {url} failed: HTTP {error.code} {detail}") from None


def upload(name: str, pack: dict, creator: dict, key: str) -> str:
    path: Path = pack["file"]
    request = {
        "assetType": "Audio",
        "displayName": PACK_TITLES.get(name, name)[:50],
        "description": "Original synthesised engine audio for Engine Workshop (tools/audio/synth.py).",
        "creationContext": {"creator": creator},
    }
    body, content_type = multipart(
        {
            "request": ("", json.dumps(request).encode(), None),
            "fileContent": (path.name, path.read_bytes(), "audio/ogg"),
        }
    )
    operation = call("POST", f"{API}/assets", key, body, content_type)
    op_path = operation.get("path", "")
    if not op_path.startswith("operations/"):
        raise RuntimeError(f"unexpected response for {name}: {operation}")
    deadline = time.time() + 300
    delay = 1.0
    while True:
        result = operation if operation.get("done") else call("GET", f"{API}/{op_path}", key)
        if result.get("done"):
            if "error" in result:
                raise RuntimeError(f"upload of {name} failed: {result['error']}")
            asset = result.get("response", {})
            asset_id = str(asset.get("assetId", ""))
            if not asset_id.isdigit():
                raise RuntimeError(f"no asset id in the result for {name}: {result}")
            state = asset.get("moderationResult", {}).get("moderationState", "unknown")
            print(f"  {name}: asset {asset_id} (moderation: {state})")
            return asset_id
        if time.time() > deadline:
            raise RuntimeError(f"timed out waiting for {op_path}")
        time.sleep(delay)
        delay = min(delay * 1.5, 8.0)
        operation = {}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    owner = parser.add_mutually_exclusive_group(required=True)
    owner.add_argument("--user-id", help="your Roblox user id (experience owned by you)")
    owner.add_argument("--group-id", help="group id (experience owned by a group)")
    parser.add_argument("--packs", nargs="*", help="only these packs (default: all)")
    parser.add_argument("--force", action="store_true", help="upload even if an id is already set")
    parser.add_argument("--dry-run", action="store_true", help="check files, do not upload")
    args = parser.parse_args()

    creator_id = args.user_id or args.group_id
    if not creator_id.isdigit():
        sys.exit("The creator id must be a number.")
    creator = {"userId": creator_id} if args.user_id else {"groupId": creator_id}

    packs = read_packs()
    ids = read_ids()
    wanted = args.packs or list(packs)
    todo = []
    for name in wanted:
        if name not in packs:
            sys.exit(f"Unknown pack {name!r}; packs: {', '.join(packs)}")
        pack = packs[name]
        path: Path = pack["file"]
        if not path.is_file():
            sys.exit(f"Missing {path}; run tools/audio/synth.py first.")
        size = path.stat().st_size
        if pack["length"] > MAX_SECONDS or size > MAX_BYTES:
            sys.exit(f"{path.name} is too long or too large for a Roblox audio upload.")
        if ids.get(name) and not args.force:
            print(f"  {name}: already uploaded as {ids[name]} (use --force to upload again)")
            continue
        todo.append(name)
        print(f"  {name}: {path.relative_to(ROOT)} ({size / 1024:.0f} KiB, {pack['length']:.1f} s)")

    if not todo:
        print("Nothing to upload.")
        return
    if args.dry_run:
        print(f"Dry run: would upload {len(todo)} pack(s) for {creator}.")
        return

    key = os.environ.get("ROBLOX_OPEN_CLOUD_KEY") or getpass.getpass("Open Cloud API key: ")
    if not key:
        sys.exit("An Open Cloud API key is required.")
    for name in todo:
        ids[name] = upload(name, packs[name], creator, key)
        write_ids(ids, packs)  # keep progress if a later upload fails
    print(f"Wrote {IDS_FILE.relative_to(ROOT)}. Rebuild the place (rojo build) to use the new ids.")


if __name__ == "__main__":
    main()
