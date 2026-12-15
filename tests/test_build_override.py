"""Unit tests for tools/build_override.py on small in-memory XML."""

from __future__ import annotations

import xml.etree.ElementTree as ET
from pathlib import Path

import pytest

import build_override as bo

DELTA = bo.PlannedDelta(
    item_id="chefsworkstation",
    element_path="WorkstationComponent/ResourceGenerator",
    attribute="MaximumRecipesPerTick",
    old_value="1",
    new_value="5",
    output_name="chefsworkstation_override.xml",
)

ITEM_XML = (
    '<Item identifier="chefsworkstation">'
    '<sprite texture="Content/Items/Workstations/workstations.png" />'
    '<Fabricator><sound file="%ModDir%/Content/Items/loop.ogg" /></Fabricator>'
    "<WorkstationComponent>"
    '<ResourceGenerator MaximumRecipesPerTick="{value}" />'
    "</WorkstationComponent>"
    "</Item>"
)


def make_item(value: str = "1") -> ET.Element:
    """Return a minimal chef item with the given MaximumRecipesPerTick."""
    return ET.fromstring(ITEM_XML.format(value=value))


def make_game(tmp_path: Path, items_xml: str) -> Path:
    """Write a fake install with a DLC filelist and Workstations.xml."""
    dlc = tmp_path / bo.DLC_DIR_REL
    (dlc / "Content" / "Items").mkdir(parents=True)
    (dlc / "filelist.xml").write_bytes(
        b'\xef\xbb\xbf<?xml version="1.0" encoding="UTF-8" ?>'
        b'<ContentPackage name=" Home &amp; Harbor Expansion " />'
    )
    (tmp_path / bo.DLC_WORKSTATIONS_REL).write_text(items_xml, encoding="utf-8")
    return tmp_path


def test_apply_delta_wrong_old_value() -> None:
    """A DLC value other than the planned old value stops the build."""
    with pytest.raises(bo.OverrideBuildError, match=r"expected MaximumRecipesPerTick"):
        bo.apply_delta(make_item("2"), DELTA)


def test_apply_delta_element_not_unique() -> None:
    """Two ResourceGenerators make the target ambiguous."""
    item = make_item()
    component = item.find("WorkstationComponent")
    assert component is not None
    ET.SubElement(component, "ResourceGenerator", MaximumRecipesPerTick="1")
    with pytest.raises(bo.OverrideBuildError, match=r"expected 1 .*found 2"):
        bo.apply_delta(item, DELTA)


def test_find_item_no_match() -> None:
    """A missing item is an error, not an empty override."""
    root = ET.fromstring("<Items><Item identifier='other' /></Items>")
    with pytest.raises(bo.OverrideBuildError, match=r"found 0"):
        bo.find_item(root, "chefsworkstation")


def test_find_item_two_matches() -> None:
    """Two items with one identifier, at any depth, are ambiguous."""
    root = ET.fromstring(
        "<Items><Item identifier='chefsworkstation' />"
        "<Override><Item identifier='chefsworkstation' /></Override></Items>"
    )
    with pytest.raises(bo.OverrideBuildError, match=r"found 2"):
        bo.find_item(root, "chefsworkstation")


def test_find_item_inside_override() -> None:
    """An item nested in <Override> is found like a top-level one."""
    root = ET.fromstring(
        "<Items><Override><Item identifier='chefsworkstation' /></Override></Items>"
    )
    assert bo.find_item(root, "chefsworkstation").get("identifier") == (
        "chefsworkstation"
    )


def test_rewrite_mod_dir_paths_counts_zero_without_mod_dir() -> None:
    """Relative paths are left alone and not counted."""
    item = ET.fromstring("<Item><sprite texture='Content/a.png' /></Item>")
    assert bo.rewrite_mod_dir_paths(item, "Home & Harbor Expansion") == 0
    sprite = item.find("sprite")
    assert sprite is not None
    assert sprite.get("texture") == "Content/a.png"


def test_build_fails_when_nothing_to_rewrite(tmp_path: Path) -> None:
    """An item with no %ModDir% path means the DLC changed under us."""
    xml = (
        "<Items>"
        + ITEM_XML.format(value="1").replace("%ModDir%", "Content")
        + "</Items>"
    )
    game = make_game(tmp_path, xml)
    with pytest.raises(bo.OverrideBuildError, match=r"no %ModDir% path to rewrite"):
        bo.build_override_xml(game, DELTA)


def test_build_happy_path(tmp_path: Path) -> None:
    """The planned value changes, paths point at the DLC, all inside Override."""
    game = make_game(
        tmp_path,
        "<Items><Override>" + ITEM_XML.format(value="1") + "</Override></Items>",
    )
    text = bo.build_override_xml(game, DELTA)
    root = ET.fromstring(text)
    assert root.tag == "Items"
    override = root.find("Override")
    assert override is not None
    item = override.find("Item")
    assert item is not None
    generator = item.find(DELTA.element_path)
    assert generator is not None
    assert generator.get("MaximumRecipesPerTick") == "5"
    sound = item.find("Fabricator/sound")
    assert sound is not None
    assert (
        sound.get("file") == "%ModDir:Home & Harbor Expansion%/Content/Items/loop.ogg"
    )
    sprite = item.find("sprite")
    assert sprite is not None
    assert sprite.get("texture") == "Content/Items/Workstations/workstations.png"
    assert text == bo.build_override_xml(game, DELTA)
