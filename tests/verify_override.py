"""Verify the generated workstation overrides against the installed DLC.

For every entry in ``tools/build_override.py``'s ``PLANNED_DELTAS`` this checks
that the generated file:

* is ``<Items><Override><Item/></Override></Items>`` holding the one item, so
  the game loads it as an override (``GenericPrefabFile.LoadFromXElement``);
* differs from the current DLC item only by the planned attribute change and
  by asset paths that resolve to the very same file;
* references only asset files that exist where the game will look for them,
  resolved the way ``ContentPath`` and ``ItemPrefab.GetTexturePath`` do from
  this package;
* is registered in the mod's ``filelist.xml``.

It reads the real installed DLC file, never a fixture.
"""

from __future__ import annotations

import argparse
import logging
import re
import sys
import xml.etree.ElementTree as ET
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import build_override as bo

logger = logging.getLogger(__name__)
logger.addHandler(logging.NullHandler())

MOD_PACKAGE_NAME = "Outpost Supply Lines"
OTHER_MOD_DIR_RE = re.compile(r"%ModDir:(.+?)%", re.IGNORECASE)
MOD_DIR_RE = re.compile(re.escape(bo.MOD_DIR_TOKEN), re.IGNORECASE)
ASSET_SUFFIX_RE = re.compile(r"\.(png|jpe?g|ogg|wav|xml)$", re.IGNORECASE)
PATH_KEYS = frozenset({"texture", "file", "sound"})


class Package:
    """A content package as path resolution needs it: name and folder."""

    def __init__(self, name: str, directory: Path) -> None:
        """Store the package name and the folder holding its filelist."""
        self.name = name
        self.directory = directory


def is_path_value(key: str, value: str) -> bool:
    """Return True when an attribute holds a file path the game will load."""
    return (
        key.lower() in PATH_KEYS
        or "%moddir" in value.lower()
        or ASSET_SUFFIX_RE.search(value) is not None
    )


def installed_packages(game_dir: Path) -> dict[str, Package]:
    """Return the vanilla and DLC packages of the install, keyed by lower name.

    ``ContentPath`` looks names up in ``ContentPackageManager.AllPackages``
    (vanilla, local, Workshop and DLC packages) with ``Identifier`` equality,
    which ignores case.
    """
    packages: dict[str, Package] = {}
    filelists = [game_dir / "Content" / "ContentPackages" / "Vanilla.xml"]
    filelists += sorted((game_dir / "DLC").glob("*/filelist.xml"))
    for filelist in filelists:
        name = bo.read_package_name(filelist)
        packages[name.lower()] = Package(name, filelist.parent)
    return packages


def resolve_asset(
    key: str,
    value: str,
    owner: Package,
    xml_dir: Path,
    game_dir: Path,
    packages: Mapping[str, Package],
) -> Path:
    """Resolve an asset attribute the way the game does for ``owner``'s XML.

    * ``texture`` with no ``/`` and no ``%ModDir``: relative to the XML
      file's folder (``ItemPrefab.GetTexturePath``,
      ``XMLExtensions.DoesAttributeReferenceFileNameAlone``).
    * ``%ModDir%``: the owning package's folder (``ContentPath.Value``).
    * ``%ModDir:<name>%``: the folder of the package with that name.
    * anything else: relative to the game folder, the working directory
      (``ContentPath.FullPath`` is ``Path.GetFullPath(Value)``).

    Raises:
        bo.OverrideBuildError: If a ``%ModDir:<name>%`` package is not
            installed (the game throws ``MissingContentPackageException``).
    """
    if key.lower() == "texture" and "/" not in value and "%moddir" not in value.lower():
        return xml_dir / value

    def other_package_dir(match: re.Match[str]) -> str:
        package = packages.get(match.group(1).strip().lower())
        if package is None:
            raise bo.OverrideBuildError(f"no installed package {match.group(1)!r}")
        return package.directory.as_posix()

    resolved = OTHER_MOD_DIR_RE.sub(other_package_dir, value)
    resolved = MOD_DIR_RE.sub(lambda _: owner.directory.as_posix(), resolved)
    path = Path(resolved)
    return path if path.is_absolute() else game_dir / path


def compare(
    dlc: ET.Element,
    mod: ET.Element,
    where: str,
    delta: bo.PlannedDelta,
    same_file: Callable[[str, str, str], bool],
    errors: list[str],
    hits: list[str],
) -> None:
    """Compare a DLC element with its generated copy, recursively.

    Args:
        dlc: Element from the installed DLC.
        mod: The matching element in the generated file.
        where: Element path from the item, for messages.
        delta: The planned change for this item.
        same_file: ``same_file(key, dlc_value, mod_value)`` is True when both
            values resolve to one file (DLC value from the DLC package, mod
            value from this package).
        errors: Collects every unplanned difference.
        hits: Collects each place the planned change was found.
    """
    if dlc.tag != mod.tag:
        errors.append(f"{where}: tag {dlc.tag!r} -> {mod.tag!r}")
        return
    if (dlc.text or "").strip() != (mod.text or "").strip():
        errors.append(f"{where}: text changed")
    for key in sorted(set(dlc.attrib) | set(mod.attrib)):
        old, new = dlc.get(key), mod.get(key)
        if old == new:
            continue
        if old is None or new is None:
            errors.append(f"{where}/@{key}: {old!r} -> {new!r} (added or removed)")
        elif (
            where == f"{delta.item_id}/{delta.element_path}"
            and key == delta.attribute
            and (old, new) == (delta.old_value, delta.new_value)
        ):
            hits.append(f"{where}/@{key}")
        elif is_path_value(key, old) and same_file(key, old, new):
            continue
        else:
            errors.append(f"{where}/@{key}: unplanned {old!r} -> {new!r}")
    dlc_children, mod_children = list(dlc), list(mod)
    if len(dlc_children) != len(mod_children):
        errors.append(f"{where}: {len(dlc_children)} -> {len(mod_children)} children")
        return
    for index, (dlc_child, mod_child) in enumerate(
        zip(dlc_children, mod_children, strict=True)
    ):
        child = f"{where}/{dlc_child.tag}"
        if [c.tag for c in dlc_children].count(dlc_child.tag) > 1:
            child += f"[{index}]"
        compare(dlc_child, mod_child, child, delta, same_file, errors, hits)


def display(path: Path, game_dir: Path, root: Path) -> str:
    """Return ``path`` relative to the repo or the game folder, never absolute."""
    full = path.resolve()
    for base, prefix in ((root, ""), (game_dir, "<game>/")):
        if full.is_relative_to(base.resolve()):
            return prefix + full.relative_to(base.resolve()).as_posix()
    return path.name


def generated_item(
    path: Path, delta: bo.PlannedDelta, errors: list[str]
) -> ET.Element | None:
    """Return the one item of a generated file, checking the override nesting."""
    root = bo.parse_xml_file(path)
    overrides = [child for child in root if child.tag == "Override"]
    if root.tag != "Items" or len(root) != 1 or len(overrides) != 1:
        errors.append(f"{path.name}: expected <Items> holding one <Override>")
        return None
    items = list(overrides[0])
    if len(items) != 1 or items[0].tag != "Item":
        errors.append(f"{path.name}: expected one <Item> inside <Override>")
        return None
    if items[0].get("identifier") != delta.item_id:
        errors.append(f"{path.name}: identifier is {items[0].get('identifier')!r}")
        return None
    return items[0]


def verify_item(
    delta: bo.PlannedDelta,
    game_dir: Path,
    root: Path,
    packages: Mapping[str, Package],
    errors: list[str],
) -> list[str]:
    """Verify one generated override; return the asset files it resolved."""
    dlc_owner = packages[bo.read_package_name(game_dir / bo.DLC_FILELIST_REL).lower()]
    mod_owner = Package(MOD_PACKAGE_NAME, root / bo.MOD_DIR_REL)
    dlc_xml_dir = (game_dir / bo.DLC_WORKSTATIONS_REL).parent
    path = bo.output_path(delta, root)
    mod_xml_dir = path.parent

    def mod_resolve(key: str, value: str) -> Path:
        return resolve_asset(key, value, mod_owner, mod_xml_dir, game_dir, packages)

    def same_file(key: str, old: str, new: str) -> bool:
        before = resolve_asset(key, old, dlc_owner, dlc_xml_dir, game_dir, packages)
        return before.resolve() == mod_resolve(key, new).resolve()

    item = generated_item(path, delta, errors)
    if item is None:
        return []
    dlc_item = bo.find_item(
        bo.parse_xml_file(game_dir / bo.DLC_WORKSTATIONS_REL), delta.item_id
    )
    hits: list[str] = []
    compare(dlc_item, item, delta.item_id, delta, same_file, errors, hits)
    if len(hits) != 1:
        errors.append(
            f"{delta.item_id}: planned change found {len(hits)} times, want 1"
        )

    resolved: list[str] = []
    checked = 0
    for node in item.iter():
        for key, value in node.attrib.items():
            if not is_path_value(key, value):
                continue
            checked += 1
            target = mod_resolve(key, value)
            shown = display(target, game_dir, root)
            if not target.is_file():
                errors.append(f"{delta.item_id}: {key}={value!r} -> missing {shown}")
            else:
                resolved.append(shown)
    if checked == 0:
        errors.append(f"{delta.item_id}: no asset path found to check")
    return resolved


def verify_filelist(root: Path, errors: list[str]) -> None:
    """Check the package name and that every generated file is registered."""
    filelist = bo.parse_xml_file(root / bo.MOD_DIR_REL / "filelist.xml")
    if filelist.get("name") != MOD_PACKAGE_NAME:
        errors.append(f"filelist.xml: name is {filelist.get('name')!r}")
    registered = {child.get("file") for child in filelist if child.tag == "Item"}
    for delta in bo.PLANNED_DELTAS:
        entry = f"{bo.MOD_DIR_TOKEN}/Items/{delta.output_name}"
        if entry not in registered:
            errors.append(f"filelist.xml: no <Item file={entry!r}/>")


def verify(game_dir: Path, root: Path) -> list[str]:
    """Run every check; return the resolved asset files.

    Raises:
        bo.OverrideBuildError: Listing every failed check.
    """
    errors: list[str] = []
    packages = installed_packages(game_dir)
    assets: list[str] = []
    for delta in bo.PLANNED_DELTAS:
        assets += verify_item(delta, game_dir, root, packages, errors)
    verify_filelist(root, errors)
    if errors:
        raise bo.OverrideBuildError("\n  - ".join(["verification failed:", *errors]))
    return assets


def main(argv: Sequence[str] | None = None) -> int:
    """Run the verifier.

    Args:
        argv: Command-line arguments (default: ``sys.argv[1:]``).

    Returns:
        0 when every check passes, 1 otherwise.
    """
    parser = argparse.ArgumentParser(
        description="Verify the generated overrides against the installed DLC."
    )
    parser.add_argument(
        "--game", type=Path, required=True, help="Barotrauma install folder."
    )
    args = parser.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format="%(levelname)s: %(message)s")
    try:
        assets = verify(args.game, bo.repo_root())
    except bo.OverrideBuildError as err:
        logger.error("%s", err)
        return 1
    for delta in bo.PLANNED_DELTAS:
        logger.info(
            "OK %s: only %s %s -> %s differs from the DLC item",
            delta.item_id,
            delta.attribute,
            delta.old_value,
            delta.new_value,
        )
    logger.info("OK assets (game-relative): %s", ", ".join(assets))
    return 0


if __name__ == "__main__":
    sys.exit(main())
