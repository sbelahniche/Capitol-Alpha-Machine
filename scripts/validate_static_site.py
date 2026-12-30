#!/usr/bin/env python3
"""Validate generated static SEO and data assets before committing them."""

from __future__ import annotations

import datetime as dt
import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
REQUIRED_PAGES = [
    "index.html",
    "machine/index.html",
    "methodology/index.html",
    "data/index.html",
    "updates/latest/index.html",
    "datasets/committee-risk/index.html",
    "faq/index.html",
    "scenes/capital-flow/index.html",
    "scenes/the-ledger/index.html",
    "scenes/exposure-index/index.html",
    "scenes/returns-spectrum/index.html",
    "scenes/timing-lattice/index.html",
    "scenes/one-second/index.html",
]
REQUIRED_XML = ["sitemap.xml", "rss.xml", "og-image.svg"]
REQUIRED_TEXT = ["sitemap.txt"]
REQUIRED_SCENES = [
    "CAPITOL_TRADES_SCENE01",
    "CAPITOL_TRADES_SCENE02",
    "CAPITOL_TRADES_SCENE04",
    "CAPITOL_TRADES_SCENE05",
    "CAPITOL_TRADES_SCENE06",
]
EXPECTED_SCENE_ORDER = ["scene05", "scene03", "scene01", "scene02", "scene04", "scene06"]
EXPECTED_SCENE_LABELS = [
    "01 · Policy Proximity",
    "02 · Exposure Index",
    "03 · Capital Flow",
    "04 · The Ledger",
    "05 · Returns Spectrum",
    "06 · One Second",
]
EXPECTED_SCENE_PATHS = [
    "/scenes/timing-lattice",
    "/scenes/exposure-index",
    "/scenes/capital-flow",
    "/scenes/the-ledger",
    "/scenes/returns-spectrum",
    "/scenes/one-second",
]


def read_js_object(bundle: str, name: str) -> dict[str, Any]:
    marker = f"window.{name}="
    start = bundle.index(marker) + len(marker)
    obj, _ = json.JSONDecoder().raw_decode(bundle[start:])
    return obj


def json_ld_blocks(html_text: str) -> list[Any]:
    blocks: list[Any] = []
    pattern = re.compile(
        r'<script[^>]+type=["\']application/ld\+json["\'][^>]*>(.*?)</script>',
        re.DOTALL | re.IGNORECASE,
    )
    for match in pattern.finditer(html_text):
        blocks.append(json.loads(match.group(1)))
    return blocks


def collect_dataset_nodes(value: Any) -> list[dict[str, Any]]:
    datasets: list[dict[str, Any]] = []
    if isinstance(value, dict):
        types = value.get("@type")
        if types == "Dataset" or (isinstance(types, list) and "Dataset" in types):
            datasets.append(value)
        for child in value.values():
            datasets.extend(collect_dataset_nodes(child))
    elif isinstance(value, list):
        for child in value:
            datasets.extend(collect_dataset_nodes(child))
    return datasets


def validate_bundle(errors: list[str]) -> None:
    path = ROOT / "capitoltrades_data.js"
    if not path.exists():
        errors.append("Missing capitoltrades_data.js")
        return
    text = path.read_text(encoding="utf-8")
    scenes: dict[str, dict[str, Any]] = {}
    for name in REQUIRED_SCENES:
        try:
            scenes[name] = read_js_object(text, name)
        except Exception as exc:
            errors.append(f"Could not parse {name}: {exc}")
    if errors:
        return

    scene01 = scenes["CAPITOL_TRADES_SCENE01"]
    meta01 = scene01.get("meta", {})
    weeks = scene01.get("weeks", [])
    if meta01.get("publicVolumeTotal", 0) < 2_000_000_000:
        errors.append("Scene 01 is missing the headline public disclosed-volume total")
    if not weeks:
        errors.append("Scene 01 is missing weekly flow rows")
    elif not any("gross" in week for week in weeks) and not scene01.get("trades"):
        errors.append("Scene 01 needs gross weekly volume or tape trades for derived gross volume")
    if not scene01.get("trades"):
        errors.append("Scene 01 is missing the bottom tape trades")

    scene02 = scenes["CAPITOL_TRADES_SCENE02"]
    if not scene02.get("TR") or not scene02.get("TICK") or not scene02.get("MEM"):
        errors.append("Scene 02 compact payload is incomplete")

    scene04 = scenes["CAPITOL_TRADES_SCENE04"]
    if len(scene04.get("TR", [])) < 500 or len(scene04.get("MEM", [])) < 10:
        errors.append("Scene 04 has too few priced rows for production")

    scene05 = scenes["CAPITOL_TRADES_SCENE05"]
    if not scene05.get("events") or not scene05.get("trades"):
        errors.append("Scene 05 needs events and proximity-linked trades")

    batches = scenes["CAPITOL_TRADES_SCENE06"].get("batches", [])
    if not batches:
        errors.append("One Second has no publication batches")
    for batch in batches:
        count = sum(len(ids) for _, ids in batch["days"])
        for field in ("owners", "members"):
            if sum(n for _, n in batch.get(field, [])) != count:
                errors.append(f"One Second {field} count mismatch at {batch['published']}")
        for day, ids in batch["days"]:
            if day > batch["published"][:10] or not ids or not all(0 < abs(i) <= len(batch["symbols"]) for i in ids):
                errors.append(f"Invalid One Second records for {day}")


def validate_scene03(errors: list[str]) -> None:
    prototype_path = ROOT / "prototypes" / "scene03_exposure_index.html"
    index_path = ROOT / "machine/index.html"
    if not prototype_path.exists():
        errors.append("Missing Scene 03 prototype")
        return
    try:
        prototype = prototype_path.read_text(encoding="utf-8")
        marker = "const DATA = "
        start = prototype.index(marker) + len(marker)
        payload, _ = json.JSONDecoder().raw_decode(prototype[start:])
    except Exception as exc:
        errors.append(f"Could not parse Scene 03 payload: {exc}")
        return

    if "(function(){\n'use strict';" not in prototype or "\n})();" not in prototype:
        errors.append("Scene 03 animation wrapper is incomplete")
    if (
        "crypto.getRandomValues" not in prototype
        or "function shuffledOrder(previousOrder)" not in prototype
        or "function orderForBatch(batch)" not in prototype
    ):
        errors.append("Scene 03 politician order is not randomized")

    members = payload.get("members", [])
    meta = payload.get("meta", {})
    if len(members) < 20:
        errors.append("Scene 03 has too few ranked members")
    if int(meta.get("nTrades") or 0) < 1_000:
        errors.append("Scene 03 has too few trades")
    if int(meta.get("nPol") or 0) < len(members):
        errors.append("Scene 03 politician count is inconsistent")
    if not meta.get("window"):
        errors.append("Scene 03 is missing its data window")
    for member in members:
        if len(member.get("cnt", [])) != 11 or len(member.get("val", [])) != 11:
            errors.append(f"Scene 03 sector vectors are incomplete for {member.get('name')}")
        if not member.get("worst"):
            errors.append(f"Scene 03 is missing a flagged trade for {member.get('name')}")

    try:
        index = index_path.read_text(encoding="utf-8")
        opening = '<script id="scene03-html" type="application/json">'
        start = index.index(opening) + len(opening)
        end = index.index("</script>", start)
        embedded = json.loads(index[start:end])
        if embedded != prototype:
            errors.append("Scene 03 prototype and machine embed are out of sync")
    except Exception as exc:
        errors.append(f"Could not parse embedded Scene 03 HTML: {exc}")


def validate_scene_order(errors: list[str]) -> None:
    path = ROOT / "machine/index.html"
    if not path.exists():
        return
    text = path.read_text(encoding="utf-8")
    scene06 = re.search(r'<script id="scene06-html" type="application/json">(.*?)</script>', text, re.S)
    if not scene06 or json.loads(scene06[1]) != (ROOT / "prototypes/scene06_one_second.html").read_text():
        errors.append("Rebuild the One Second machine embed with build_screensaver_previews.py")
    switcher_match = re.search(
        r'<nav class="scene-switcher"[^>]*>(.*?)</nav>', text, re.DOTALL
    )
    if not switcher_match:
        errors.append("Machine is missing the scene switcher")
        return
    order = re.findall(r'data-scene="(scene\d+)"', switcher_match.group(1))
    if order != EXPECTED_SCENE_ORDER:
        errors.append(
            f"Machine scene order is {order}; expected {EXPECTED_SCENE_ORDER}"
        )
    labels = [
        re.sub(r"\s+", " ", label).strip()
        for label in re.findall(r'<button[^>]*>(.*?)</button>', switcher_match.group(1))
    ]
    if labels != EXPECTED_SCENE_LABELS:
        errors.append(
            f"Machine scene labels are {labels}; expected {EXPECTED_SCENE_LABELS}"
        )
    if "const initialScene = scenes[requestedScene] ? requestedScene : 'scene05';" not in text:
        errors.append("Policy Proximity is not the default machine scene")

    for rel_path in [path for path in REQUIRED_PAGES if path.startswith("scenes/")]:
        scene_page = ROOT / rel_path
        if not scene_page.exists():
            continue
        page_text = scene_page.read_text(encoding="utf-8")
        nav_match = re.search(
            r'<nav class="links" aria-label="Scene pages">(.*?)</nav>',
            page_text,
            re.DOTALL,
        )
        if not nav_match:
            errors.append(f"{rel_path} is missing scene navigation")
            continue
        paths = re.findall(r'href="([^"]+)"', nav_match.group(1))
        if paths != EXPECTED_SCENE_PATHS:
            errors.append(
                f"{rel_path} scene navigation is {paths}; "
                f"expected {EXPECTED_SCENE_PATHS}"
            )
        nav_labels = [
            re.sub(r"\s+", " ", label).strip()
            for label in re.findall(r'<a[^>]*>(.*?)</a>', nav_match.group(1))
        ]
        expected_nav_labels = [label.replace(" · ", " - ") for label in EXPECTED_SCENE_LABELS]
        if nav_labels != expected_nav_labels:
            errors.append(
                f"{rel_path} scene labels are {nav_labels}; "
                f"expected {expected_nav_labels}"
            )


def validate_pages(errors: list[str]) -> None:
    for rel_path in REQUIRED_PAGES:
        path = ROOT / rel_path
        if not path.exists():
            errors.append(f"Missing page: {rel_path}")
            continue
        text = path.read_text(encoding="utf-8")
        if "<title>" not in text:
            errors.append(f"Page has no title: {rel_path}")
        if "meta name=\"description\"" not in text:
            errors.append(f"Page has no meta description: {rel_path}")
        try:
            blocks = json_ld_blocks(text)
        except Exception as exc:
            errors.append(f"Invalid JSON-LD in {rel_path}: {exc}")
            continue
        if not blocks:
            errors.append(f"Page has no JSON-LD: {rel_path}")
        for dataset in collect_dataset_nodes(blocks):
            name = dataset.get("name")
            description = dataset.get("description")
            license_info = dataset.get("license")
            if not isinstance(name, str) or not name.strip():
                errors.append(f"Dataset JSON-LD is missing name: {rel_path}")
            if not isinstance(description, str) or not description.strip():
                errors.append(f"Dataset JSON-LD is missing description: {rel_path}")
            if not license_info:
                errors.append(f"Dataset JSON-LD is missing license: {rel_path}")


def validate_xml(errors: list[str]) -> None:
    for rel_path in REQUIRED_XML:
        path = ROOT / rel_path
        if not path.exists():
            errors.append(f"Missing XML/SVG asset: {rel_path}")
            continue
        try:
            ET.parse(path)
        except ET.ParseError as exc:
            errors.append(f"Invalid XML/SVG in {rel_path}: {exc}")

    robots = ROOT / "robots.txt"
    if not robots.exists():
        errors.append("Missing robots.txt")
    elif "Sitemap:" not in robots.read_text(encoding="utf-8"):
        errors.append("robots.txt does not advertise the sitemap")


def validate_text_assets(errors: list[str]) -> None:
    for rel_path in REQUIRED_TEXT:
        path = ROOT / rel_path
        if not path.exists():
            errors.append(f"Missing text asset: {rel_path}")
            continue
        lines = [
            line.strip()
            for line in path.read_text(encoding="utf-8").splitlines()
            if line.strip()
        ]
        if not lines:
            errors.append(f"Text sitemap is empty: {rel_path}")
        if any(not line.startswith("https://capitolalpha.app/") for line in lines):
            errors.append(f"Text sitemap contains non-canonical URLs: {rel_path}")


def validate_latest_report_date(errors: list[str]) -> None:
    path = ROOT / "updates" / "latest" / "index.html"
    if not path.exists():
        return
    text = path.read_text(encoding="utf-8")
    match = re.search(r"Weekly report - (\d{4}-\d{2}-\d{2})", text)
    if not match:
        errors.append("Latest update page is missing the weekly report date")
        return
    try:
        report_date = dt.date.fromisoformat(match.group(1))
    except ValueError:
        errors.append(f"Latest weekly report date is invalid: {match.group(1)}")
        return

    today = dt.date.today()
    if report_date > today:
        errors.append(f"Latest weekly report date is in the future: {report_date}")
    if today.weekday() == 0 and report_date != today:
        errors.append(
            f"Latest weekly report date is stale for Monday: expected {today}, found {report_date}"
        )
    elif (today - report_date).days > 8:
        errors.append(f"Latest weekly report date is older than 8 days: {report_date}")


def main() -> None:
    errors: list[str] = []
    validate_bundle(errors)
    validate_scene03(errors)
    validate_scene_order(errors)
    validate_pages(errors)
    validate_xml(errors)
    validate_text_assets(errors)
    validate_latest_report_date(errors)
    if errors:
        print("Static site validation failed:", file=sys.stderr)
        for error in errors:
            print(f"  - {error}", file=sys.stderr)
        raise SystemExit(1)
    print("Static site validation passed.")


if __name__ == "__main__":
    main()
