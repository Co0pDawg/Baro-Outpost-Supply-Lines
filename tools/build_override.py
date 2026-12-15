"""Generate the Home & Harbor workstation XML overrides for Outpost Supply Lines.

For each entry in ``PLANNED_DELTAS``, read the installed Home & Harbor DLC's
``Workstations.xml``, copy the current ``<Item>``, apply exactly that entry's
attribute change, point ``%ModDir%`` asset paths at the DLC package (in this
package they would resolve to Outpost Supply Lines), and write the item inside
``<Items><Override>`` deterministically. The generated files are never edited
by hand; ``tests/verify_override.py`` checks them against the DLC.
"""

from __future__ import annotations

import argparse
import copy
import logging
import sys
import xml.etree.ElementTree as ET
from collections.abc import Sequence
from pathlib import Path
from typing import NamedTuple

logger = logging.getLogger(__name__)
logger.addHandler(logging.NullHandler())

DLC_DIR_REL = Path("DLC") / "Home & Harbor"
DLC_FILELIST_REL = DLC_DIR_REL / "filelist.xml"
DLC_WORKSTATIONS_REL = DLC_DIR_REL / "Content" / "Items" / "Workstations.xml"
MOD_DIR_REL = Path("OutpostSupplyLines")
MOD_DIR_TOKEN = "%ModDir%"
OTHER_MOD_DIR_FMT = "%ModDir:{0}%"


class PlannedDelta(NamedTuple):
    """One DLC item to override and the single attribute change it gets."""

    item_id: str
    element_path: str
    attribute: str
    old_value: str
    new_value: str
    output_name: str


# The single table both the generator and tests/verify_override.py read.
PLANNED_DELTAS: tuple[PlannedDelta, ...] = (
    PlannedDelta(
        item_id="chefsworkstation",
        element_path="WorkstationComponent/ResourceGenerator",
        attribute="MaximumRecipesPerTick",
        old_value="1",
        new_value="5",
        output_name="chefsworkstation_override.xml",
    ),
    PlannedDelta(
        item_id="securityammoworkstation",
        element_path="WorkstationComponent/ResourceGenerator",
        attribute="MaximumRecipesPerTick",
        old_value="1",
        new_value="5",
        output_name="securityammoworkstation_override.xml",
    ),
)


class OverrideBuildError(Exception):
    """Signal a failure while reading DLC input or generating an override."""


def repo_root() -> Path:
    """Return the repository root (the parent of ``tools/``)."""
    return Path(__file__).resolve().parent.parent


def output_path(delta: PlannedDelta, root: Path) -> Path:
    """Return where the override for ``delta`` is written under ``root``."""
    return root / MOD_DIR_REL / "Items" / delta.output_name


def parse_xml_file(path: Path) -> ET.Element:
    """Parse an XML file from bytes, so a UTF-8 BOM is handled by the parser.

    Args:
        path: File to parse.

    Returns:
        The document's root element.

    Raises:
        OverrideBuildError: If the file is missing or not well-formed XML.
    """
    try:
        data = path.read_bytes()
    except OSError as err:
        raise OverrideBuildError(f"cannot read {path}: {err}") from err
    try:
        return ET.fromstring(data)
    except ET.ParseError as err:
        raise OverrideBuildError(f"cannot parse {path}: {err}") from err


def read_package_name(filelist_path: Path) -> str:
    """Return the trimmed ``name`` of a content package's ``filelist.xml``.

    Args:
        filelist_path: The package's ``filelist.xml``.

    Returns:
        The package name, as ``ContentPackage`` reads it (``name``, trimmed).

    Raises:
        OverrideBuildError: If the file cannot be read or has no name.
    """
    name = parse_xml_file(filelist_path).get("name", "").strip()
    if not name:
        raise OverrideBuildError(f"no package name in {filelist_path}")
    return name


def find_item(root: ET.Element, item_id: str) -> ET.Element:
    """Return the one ``<Item>`` with ``identifier == item_id`` anywhere in ``root``.

    Args:
        root: Root of the DLC item file.
        item_id: The item identifier to find.

    Returns:
        The matching element (not a copy).

    Raises:
        OverrideBuildError: If there is not exactly one match.
    """
    matches = [
        element
        for element in root.iter()
        if element.tag.lower() == "item" and element.get("identifier") == item_id
    ]
    if len(matches) != 1:
        raise OverrideBuildError(
            f"expected 1 <Item identifier={item_id!r}>, found {len(matches)}"
        )
    return matches[0]


def rewrite_mod_dir_paths(item: ET.Element, package_name: str) -> int:
    """Point every ``%ModDir%`` value in ``item`` at the named package.

    ``ContentPath.Value`` replaces ``%ModDir%`` (case-insensitively) with the
    directory of the package that owns the XML file, so a copied DLC path would
    point into this mod. ``%ModDir:<name>%`` instead resolves to the package
    with that name in ``ContentPackageManager.AllPackages``, DLC included.

    Args:
        item: The copied item; changed in place.
        package_name: Name of the package the paths belong to.

    Returns:
        The number of attribute values rewritten.
    """
    replacement = OTHER_MOD_DIR_FMT.format(package_name)
    token = MOD_DIR_TOKEN.lower()
    rewritten = 0
    for node in item.iter():
        for key, value in node.attrib.items():
            if value.lower().startswith(token):
                node.set(key, replacement + value[len(MOD_DIR_TOKEN) :])
                rewritten += 1
    return rewritten


def apply_delta(item: ET.Element, delta: PlannedDelta) -> None:
    """Apply the one planned attribute change to ``item`` in place.

    Args:
        item: The copied DLC item.
        delta: The planned change.

    Raises:
        OverrideBuildError: If the target element is not unique or the
            attribute does not hold the expected old value.
    """
    targets = item.findall(delta.element_path)
    if len(targets) != 1:
        raise OverrideBuildError(
            f"{delta.item_id}: expected 1 {delta.element_path}, found {len(targets)}"
        )
    current = targets[0].get(delta.attribute)
    if current != delta.old_value:
        raise OverrideBuildError(
            f"{delta.item_id}: expected {delta.attribute}={delta.old_value!r}, "
            f"found {current!r}"
        )
    targets[0].set(delta.attribute, delta.new_value)


def generated_comment(delta: PlannedDelta) -> str:
    """Return the header comment of the generated file for ``delta``."""
    return (
        " GENERATED by tools/build_override.py from the installed Home & Harbor "
        f"DLC Content/Items/Workstations.xml; do not edit by hand. Only change: "
        f"{delta.item_id} {delta.element_path} {delta.attribute} "
        f"{delta.old_value} -> {delta.new_value} (DLC %ModDir% paths point at "
        "the DLC package). "
    )


def build_override_xml(game_dir: Path, delta: PlannedDelta) -> str:
    """Build the override document for one planned delta.

    Args:
        game_dir: Root of the Barotrauma installation.
        delta: The item and change to generate.

    Returns:
        The XML text: the changed item inside ``<Items><Override>``, LF endings.

    Raises:
        OverrideBuildError: If the DLC input is missing or not as expected.
    """
    package_name = read_package_name(game_dir / DLC_FILELIST_REL)
    dlc_root = parse_xml_file(game_dir / DLC_WORKSTATIONS_REL)
    item = copy.deepcopy(find_item(dlc_root, delta.item_id))
    apply_delta(item, delta)
    if rewrite_mod_dir_paths(item, package_name) < 1:
        raise OverrideBuildError(f"{delta.item_id}: no %ModDir% path to rewrite")

    root = ET.Element("Items")
    root.append(ET.Comment(generated_comment(delta)))
    override = ET.SubElement(root, "Override")
    override.append(item)
    ET.indent(root, space="  ")
    body = ET.tostring(root, encoding="unicode")
    return '<?xml version="1.0" encoding="utf-8"?>\n' + body + "\n"


def write_overrides(game_dir: Path, root: Path) -> list[Path]:
    """Generate every override in ``PLANNED_DELTAS``, then write them all.

    Every text is built and validated before the first file is written, so a
    failure while generating leaves every existing file unchanged.

    Args:
        game_dir: Root of the Barotrauma installation.
        root: Repository root the outputs are written under.

    Returns:
        The written files.

    Raises:
        OverrideBuildError: If generation, creating a folder or writing fails.
    """
    texts = [(delta, build_override_xml(game_dir, delta)) for delta in PLANNED_DELTAS]
    written: list[Path] = []
    for delta, text in texts:
        path = output_path(delta, root)
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
        except OSError as err:
            raise OverrideBuildError(f"cannot create {path.parent}: {err}") from err
        try:
            with path.open("w", encoding="utf-8", newline="\n") as handle:
                handle.write(text)
        except OSError as err:
            raise OverrideBuildError(f"cannot write {path}: {err}") from err
        logger.info("wrote %s", path.relative_to(root).as_posix())
        written.append(path)
    return written


def main(argv: Sequence[str] | None = None) -> int:
    """Run the generator.

    Args:
        argv: Command-line arguments (default: ``sys.argv[1:]``).

    Returns:
        0 on success, 1 on failure.
    """
    parser = argparse.ArgumentParser(
        description="Generate the Home & Harbor workstation XML overrides."
    )
    parser.add_argument(
        "--game", type=Path, required=True, help="Barotrauma install folder."
    )
    args = parser.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format="%(levelname)s: %(message)s")
    try:
        write_overrides(args.game, repo_root())
    except OverrideBuildError as err:
        logger.error("%s", err)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
