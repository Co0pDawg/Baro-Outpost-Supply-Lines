"""Unit tests for tests/verify_override.py on a small fake install and repo."""

from __future__ import annotations

import xml.etree.ElementTree as ET
from collections.abc import Mapping
from pathlib import Path

import pytest
import verify_override as vo

import build_override as bo

CHEF = bo.PLANNED_DELTAS[0]
DLC_NAME = "Home & Harbor Expansion"

ITEM_XML = (
    '<Item identifier="{identifier}">'
    '<sprite texture="Content/Items/Workstations/workstations.png" />'
    '<Fabricator><sound file="%ModDir%/Content/Items/loop.ogg" /></Fabricator>'
    "<WorkstationComponent>"
    '<ResourceGenerator MaximumRecipesPerTick="1" />'
    "</WorkstationComponent>"
    "</Item>"
)


def make_game(tmp_path: Path) -> Path:
    """Write a fake install: vanilla and DLC filelists, both DLC items, assets."""
    game = tmp_path / "game"
    vanilla = game / "Content" / "ContentPackages" / "Vanilla.xml"
    vanilla.parent.mkdir(parents=True)
    vanilla.write_text('<contentpackage name="Vanilla" />', encoding="utf-8")
    dlc = game / bo.DLC_DIR_REL
    (dlc / "Content" / "Items").mkdir(parents=True)
    (dlc / "filelist.xml").write_text(
        f'<contentpackage name=" {DLC_NAME.replace("&", "&amp;")} " />',
        encoding="utf-8",
    )
    items = "".join(ITEM_XML.format(identifier=d.item_id) for d in bo.PLANNED_DELTAS)
    (game / bo.DLC_WORKSTATIONS_REL).write_text(
        f"<Items><Override>{items}</Override></Items>", encoding="utf-8"
    )
    (dlc / "Content" / "Items" / "loop.ogg").write_bytes(b"")
    sprite = game / "Content" / "Items" / "Workstations" / "workstations.png"
    sprite.parent.mkdir(parents=True)
    sprite.write_bytes(b"")
    return game


def make_repo(tmp_path: Path, game: Path) -> Path:
    """Write a fake repo: the mod filelist and freshly generated overrides."""
    repo = tmp_path / "repo"
    mod = repo / bo.MOD_DIR_REL
    mod.mkdir(parents=True)
    entries = "".join(
        f'<Item file="%ModDir%/Items/{d.output_name}" />' for d in bo.PLANNED_DELTAS
    )
    (mod / "filelist.xml").write_text(
        f'<contentpackage name="Outpost Supply Lines">{entries}</contentpackage>',
        encoding="utf-8",
    )
    bo.write_overrides(game, repo)
    return repo


@pytest.fixture
def install(tmp_path: Path) -> tuple[Path, Path]:
    """Return a fake game folder and a fake repo whose overrides verify."""
    game = make_game(tmp_path)
    return game, make_repo(tmp_path, game)


def edit_override(repo: Path, old: str, new: str) -> None:
    """Replace ``old`` with ``new`` in the chef override; ``old`` must occur."""
    path = bo.output_path(CHEF, repo)
    text = path.read_text(encoding="utf-8")
    assert old in text
    path.write_text(text.replace(old, new), encoding="utf-8")


def run_compare(dlc_xml: str, mod_xml: str) -> tuple[list[str], list[str]]:
    """Compare two chef items; path values count as the same file when equal."""
    errors: list[str] = []
    hits: list[str] = []

    def same_file(key: str, old: str, new: str) -> bool:
        return old == new

    vo.compare(
        ET.fromstring(dlc_xml),
        ET.fromstring(mod_xml),
        CHEF.item_id,
        CHEF,
        same_file,
        errors,
        hits,
    )
    return errors, hits


def chef(replace: Mapping[str, str] | None = None) -> str:
    """Return the chef item XML with each ``old: new`` text replacement made."""
    xml = ITEM_XML.format(identifier=CHEF.item_id)
    for old, new in (replace or {}).items():
        assert old in xml
        xml = xml.replace(old, new)
    return xml


PLANNED = '<ResourceGenerator MaximumRecipesPerTick="5" />'
ORIGINAL = '<ResourceGenerator MaximumRecipesPerTick="1" />'
SPRITE = '<sprite texture="Content/Items/Workstations/workstations.png" />'


def test_compare_planned_change_is_one_hit() -> None:
    """The planned 1 -> 5 is recorded once and is not an error."""
    errors, hits = run_compare(chef(), chef().replace(ORIGINAL, PLANNED))
    assert errors == []
    assert hits == [f"{CHEF.item_id}/{CHEF.element_path}/@{CHEF.attribute}"]


def test_compare_unplanned_attribute() -> None:
    """An attribute the DLC item does not have is reported."""
    mod = (
        chef().replace(ORIGINAL, PLANNED).replace("<Fabricator>", '<Fabricator x="1">')
    )
    errors, _ = run_compare(chef(), mod)
    assert errors == ["chefsworkstation/Fabricator/@x: None -> '1' (added or removed)"]


def test_compare_wrong_value() -> None:
    """The planned attribute with another value is unplanned, and no hit."""
    mod = chef().replace(ORIGINAL, ORIGINAL.replace('"1"', '"6"'))
    errors, hits = run_compare(chef(), mod)
    assert hits == []
    assert errors == [
        "chefsworkstation/WorkstationComponent/ResourceGenerator"
        "/@MaximumRecipesPerTick: unplanned '1' -> '6'"
    ]


def test_compare_path_to_another_file() -> None:
    """A path value that resolves to a different file is unplanned."""
    mod = chef().replace(ORIGINAL, PLANNED).replace("workstations.png", "other.png")
    errors, _ = run_compare(chef(), mod)
    assert len(errors) == 1
    assert errors[0].startswith("chefsworkstation/sprite/@texture: unplanned")


@pytest.mark.parametrize(
    ("mod", "message"),
    [
        (
            chef({SPRITE: "", ORIGINAL: PLANNED}),
            "chefsworkstation: 3 -> 2 children",
        ),
        (
            chef().replace(ORIGINAL, PLANNED).replace("</Item>", "<extra /></Item>"),
            "chefsworkstation: 3 -> 4 children",
        ),
    ],
    ids=["missing child", "extra child"],
)
def test_compare_child_count(mod: str, message: str) -> None:
    """A missing or an extra child element is reported."""
    errors, _ = run_compare(chef(), mod)
    assert errors == [message]


def test_compare_text_changed() -> None:
    """Changed element text is reported."""
    mod = chef().replace(ORIGINAL, PLANNED).replace("<Fabricator>", "<Fabricator>x")
    errors, _ = run_compare(chef(), mod)
    assert errors == ["chefsworkstation/Fabricator: text changed"]


def test_verify_passes_on_generated_files(install: tuple[Path, Path]) -> None:
    """Freshly generated overrides verify, with every asset resolved."""
    game, repo = install
    assets = vo.verify(game, repo)
    assert len(assets) == 2 * len(bo.PLANNED_DELTAS)


def test_verify_unknown_package(install: tuple[Path, Path]) -> None:
    """A %ModDir:<name>% naming no installed package stops verification."""
    game, repo = install
    edit_override(repo, f"%ModDir:{DLC_NAME.replace('&', '&amp;')}%", "%ModDir:Nope%")
    with pytest.raises(bo.OverrideBuildError, match="no installed package 'Nope'"):
        vo.verify(game, repo)


def test_verify_missing_asset(install: tuple[Path, Path]) -> None:
    """An asset file that does not exist is reported."""
    game, repo = install
    (game / bo.DLC_DIR_REL / "Content" / "Items" / "loop.ogg").unlink()
    with pytest.raises(bo.OverrideBuildError) as info:
        vo.verify(game, repo)
    assert "-> missing <game>/DLC/Home & Harbor/Content/Items/loop.ogg" in str(
        info.value
    )


def test_verify_missing_filelist_entry(install: tuple[Path, Path]) -> None:
    """A generated file the mod's filelist does not register is reported."""
    game, repo = install
    filelist = repo / bo.MOD_DIR_REL / "filelist.xml"
    text = filelist.read_text(encoding="utf-8")
    filelist.write_text(
        text.replace(f'<Item file="%ModDir%/Items/{CHEF.output_name}" />', ""),
        encoding="utf-8",
    )
    with pytest.raises(bo.OverrideBuildError) as info:
        vo.verify(game, repo)
    entry = f"%ModDir%/Items/{CHEF.output_name}"
    assert f"filelist.xml: no <Item file={entry!r}/>" in str(info.value)


def test_verify_missing_override(install: tuple[Path, Path]) -> None:
    """An item not nested in <Override> is reported."""
    game, repo = install
    edit_override(repo, "<Override>", "")
    edit_override(repo, "</Override>", "")
    with pytest.raises(bo.OverrideBuildError) as info:
        vo.verify(game, repo)
    assert f"{CHEF.output_name}: expected <Items> holding one <Override>" in str(
        info.value
    )


def test_verify_unplanned_change_in_file(install: tuple[Path, Path]) -> None:
    """An unplanned edit in a generated file fails the whole run."""
    game, repo = install
    edit_override(repo, 'MaximumRecipesPerTick="5"', 'MaximumRecipesPerTick="6"')
    with pytest.raises(bo.OverrideBuildError) as info:
        vo.verify(game, repo)
    message = str(info.value)
    assert "unplanned '1' -> '6'" in message
    assert "planned change found 0 times, want 1" in message
