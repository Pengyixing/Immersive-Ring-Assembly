#!/usr/bin/env python3
"""Check a downloaded source snapshot. No network or hardware access."""
from pathlib import Path
import hashlib
import json
import re
import shutil
import subprocess
from urllib.parse import urlsplit, unquote, parse_qs

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / "docs"
FILMS = {"inside-the-ring": 158, "cutaway": 54, "walkway": 36,
         "manual-control": 41, "free-view": 29, "key-segment": 27, "shared-view": 24}


def require(valid, message):
    if not valid:
        raise SystemExit(message)


def digest(path):
    with path.open("rb") as source:
        h = hashlib.sha256()
        for block in iter(lambda: source.read(1024 * 1024), b""):
            h.update(block)
        return h.hexdigest()


def check_mesh():
    mac = ROOT / "macOS/tsjy"
    vision = ROOT / "visionOS/tsjy-V"
    fingerprint = digest(mac / "RingSite.usdz")
    require(digest(vision / "RingSite.usdz") == fingerprint, "USDZ assets differ")
    for app in (mac, vision):
        profile = json.loads((app / "RingProfile.json").read_text(encoding="utf8"))
        require(profile["sha"] == fingerprint and profile["count"] == 10, f"Stale profile in {app}")
        require(not (app / "RingWalk.jpg").exists(), "Unexpected private reference image")
    cache = ROOT / "XREAL/UnityProject/Assets/Resources/BeamShared/SiteMesh.bytes"
    # The exporter prefixes each UTF-8 string with its little-endian UInt16 length.
    with cache.open("rb") as stream:
        def read_string():
            return stream.read(int.from_bytes(stream.read(2), "little"))
        require(read_string() == b"TSJY1", "Unknown mesh format")
        require(read_string() == fingerprint.encode(), "Stale receiver mesh")
    print("Model identity and ten-slot profiles match across three apps.")


def check_captions():
    timings = []
    for language in ("en", "zh-CN"):
        path = SITE / "transcripts" / f"inside-the-ring.{language}.srt"
        cues = []
        last_end = 0
        for number, block in enumerate(path.read_text(encoding="utf8").strip().split("\n\n"), 1):
            lines = block.splitlines()
            require(len(lines) >= 3 and lines[0] == str(number), f"Invalid cue {number} in {path.name}")
            span = []
            for value in lines[1].split(" --> "):
                match = re.fullmatch(r"(\d{2}):([0-5]\d):([0-5]\d),(\d{3})", value)
                require(match, f"Invalid timestamp in {path.name}")
                h, m, s, ms = map(int, match.groups())
                span.append(((h * 60 + m) * 60 + s) * 1000 + ms)
            require(len(span) == 2 and last_end <= span[0] < span[1] <= FILMS["inside-the-ring"] * 1000,
                    f"Cue {number} out of range in {path.name}")
            last_end = span[1]
            cues.append(span)
        timings.append(cues)
    require(len(timings[0]) == 49 and timings[0] == timings[1], "Check bilingual caption timing")


def check_media():
    check_captions()
    probes = shutil.which("ffprobe")
    lines = (SITE / "SHA256SUMS").read_text().splitlines()
    checksums = {name: value for value, name in (line.split() for line in lines)}
    require({p.stem for p in (SITE / "media").glob("*.mp4")} == set(FILMS), "Unexpected film list")
    for name, seconds in FILMS.items():
        file = SITE / "media" / (name + ".mp4")
        poster = SITE / "images" / (name + ".jpg")
        require(poster.exists(), "Missing poster for " + name)
        require((SITE / "transcripts" / (name + ".md")).exists(), "Missing transcript for " + name)
        require(digest(file) == checksums.get(file.relative_to(ROOT).as_posix()), "Video hash mismatch for " + name)
        if probes:
            report = json.loads(subprocess.check_output([probes, "-v", "error", "-of", "json",
                "-show_entries", "format=duration:stream=codec_name,width,height:stream_disposition=attached_pic",
                str(file)]))
            streams = [s for s in report["streams"] if not s["disposition"]["attached_pic"]]
            covers = [s for s in report["streams"] if s["disposition"]["attached_pic"]]
            if name == "inside-the-ring":
                require([c["codec_name"] for c in covers] == ["mjpeg"], "Expected one embedded JPEG cover")
                art = json.loads(subprocess.check_output([probes, "-v", "error", "-of", "json",
                    "-select_streams", "v:1", "-show_packets", "-show_entries", "packet=data_hash",
                    "-show_data_hash", "sha256", str(file)]))
                require([p["data_hash"] for p in art["packets"]] == ["SHA256:" + digest(poster)],
                        "The embedded film cover differs from the web poster")
            else:
                require(not covers, "Unexpected embedded cover for " + name)
            require(abs(float(report["format"]["duration"]) - seconds) < .05, "Wrong length for " + name)
            require([s["codec_name"] for s in streams] == ["h264", "aac"], "Unexpected codecs for " + name)
            require((streams[0]["width"], streams[0]["height"]) == (1600, 900), "Wrong resolution for " + name)
    print("Seven films, posters, transcripts and checksums verified.")
    print("Bilingual caption timing verified.")
    print("Duration, codecs and embedded cover verified." if probes
          else "Install ffprobe to also check duration, codecs and embedded cover.")


def check_links():
    pages = [ROOT / f for f in ("README.md", "README.zh-CN.md", "NOTICES.md", "BUILD.md", "XREAL/README.md")]
    pages.extend((SITE / "transcripts").glob("*.md"))
    for md in pages:
        for dest in re.findall(r"\]\(([^)\s]+)\)", md.read_text(encoding="utf8")):
            link = urlsplit(dest)
            if link.netloc == "pengyixing.github.io":
                params = parse_qs(link.query)
                name = params.get("film", ["inside-the-ring"])[0]
                require(name in FILMS, f"Unknown film in {dest}")
                require(0 <= int(params.get("t", [0])[0]) < FILMS[name], f"Bad time in {dest}")
            if not (link.scheme or link.netloc):
                p = (md.parent / unquote(link.path)).resolve() if link.path else md
                require(p.is_relative_to(ROOT) and p.exists(), f"Broken link in {md.name} to {dest}")
                if link.fragment:
                    slugs = [re.sub(r"[^\w\- ]", "", line).lower().replace(" ", "-")
                             for line in re.findall(r"^#+ (.+)$", p.read_text(encoding="utf8"), re.M)]
                    require(unquote(link.fragment) in slugs, f"Missing heading for {dest}")
    print(f"Links and chapter references checked in {len(pages)} Markdown files.")


if __name__ == "__main__":
    check_mesh()
    check_media()
    check_links()
