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


def make_full_game(tmp_path: Path, ammo_value: str = "1") -> Path:
    """Write a fake install holding both planned items (ammo value as given)."""
    chef = ITEM_XML.format(value="1")
    ammo = ITEM_XML.format(value=ammo_value).replace(
        'identifier="chefsworkstation"', 'identifier="securityammoworkstation"'
    )
    return make_game(tmp_path, f"<Items><Override>{chef}</Override>{ammo}</Items>")


def test_parse_xml_file_malformed(tmp_path: Path) -> None:
    """Malformed XML is an OverrideBuildError naming the file."""
    path = tmp_path / "bad.xml"
    path.write_text("<Items><Item></Items>", encoding="utf-8")
    with pytest.raises(bo.OverrideBuildError, match=r"cannot parse .*bad\.xml"):
        bo.parse_xml_file(path)


def test_parse_xml_file_missing(tmp_path: Path) -> None:
    """A missing file is an OverrideBuildError, not an OSError."""
    with pytest.raises(bo.OverrideBuildError, match=r"cannot read"):
        bo.parse_xml_file(tmp_path / "absent.xml")


@pytest.mark.parametrize("name", ["", "   "])
def test_read_package_name_empty(tmp_path: Path, name: str) -> None:
    """An empty or blank package name stops the build."""
    path = tmp_path / "filelist.xml"
    path.write_text(f'<contentpackage name="{name}" />', encoding="utf-8")
    with pytest.raises(bo.OverrideBuildError, match=r"no package name"):
        bo.read_package_name(path)


def test_write_overrides_lf_and_both_files(tmp_path: Path) -> None:
    """Both overrides are written with LF line endings only."""
    game = make_full_game(tmp_path / "game")
    root = tmp_path / "repo"
    written = bo.write_overrides(game, root)
    assert written == [bo.output_path(d, root) for d in bo.PLANNED_DELTAS]
    for path in written:
        data = path.read_bytes()
        assert b"\r" not in data
        assert data.count(b"\n") > 1


def test_write_overrides_writes_nothing_when_one_fails(tmp_path: Path) -> None:
    """A failure on the second item leaves the first file as it was."""
    game = make_full_game(tmp_path / "game", ammo_value="2")
    root = tmp_path / "repo"
    chef_path = bo.output_path(bo.PLANNED_DELTAS[0], root)
    chef_path.parent.mkdir(parents=True)
    chef_path.write_text("old", encoding="utf-8")
    with pytest.raises(bo.OverrideBuildError, match=r"securityammoworkstation"):
        bo.write_overrides(game, root)
    assert chef_path.read_text(encoding="utf-8") == "old"


def test_write_overrides_mkdir_failure(tmp_path: Path) -> None:
    """A folder that cannot be created is an OverrideBuildError."""
    game = make_full_game(tmp_path / "game")
    root = tmp_path / "repo"
    root.mkdir()
    (root / bo.MOD_DIR_REL).write_text("a file where the folder goes", encoding="utf-8")
    with pytest.raises(bo.OverrideBuildError, match=r"cannot create"):
        bo.write_overrides(game, root)


def test_main_exit_codes(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """main returns 0 after writing both files and 1 for a missing DLC."""
    root = tmp_path / "repo"
    monkeypatch.setattr(bo, "repo_root", lambda: root)
    assert bo.main(["--game", str(tmp_path / "no-game")]) == 1
    assert not root.exists()
    game = make_full_game(tmp_path / "game")
    assert bo.main(["--game", str(game)]) == 0
    assert all(bo.output_path(d, root).is_file() for d in bo.PLANNED_DELTAS)


def test_committed_overrides_hold_five_and_are_registered() -> None:
    """The shipped files raise exactly the chef and ammo stations to 5.

    Reads the committed files with no game install, and does not use
    PLANNED_DELTAS, so a changed table cannot change what this expects.
    """
    mod = Path(__file__).resolve().parent.parent / "OutpostSupplyLines"
    expected = {
        "chefsworkstation_override.xml": "chefsworkstation",
        "securityammoworkstation_override.xml": "securityammoworkstation",
    }
    assert sorted(p.name for p in (mod / "Items").glob("*.xml")) == sorted(expected)
    for name, identifier in expected.items():
        root = ET.parse(mod / "Items" / name).getroot()
        assert root.tag == "Items"
        assert [child.tag for child in root] == ["Override"]
        items = list(root[0])
        assert [(i.tag, i.get("identifier")) for i in items] == [("Item", identifier)]
        values = [
            e.get("MaximumRecipesPerTick")
            for e in items[0].iter()
            if "MaximumRecipesPerTick" in e.attrib
        ]
        assert values == ["5"]
    filelist = ET.parse(mod / "filelist.xml").getroot()
    registered = sorted(e.get("file") or "" for e in filelist if e.tag == "Item")
    assert registered == sorted(f"%ModDir%/Items/{name}" for name in expected)
