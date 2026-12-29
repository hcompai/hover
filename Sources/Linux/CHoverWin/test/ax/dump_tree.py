"""Prints the AT-SPI tree of every application on the accessibility bus: role, name, states, screen extents, actions.

Usage: dump_tree.py [max depth]. Run with the system python3 (python3-pyatspi).
"""

import sys

import pyatspi

KEPT_STATES = {
    "focused",
    "focusable",
    "checked",
    "checkable",
    "selected",
    "selectable",
    "expandable",
    "expanded",
    "editable",
    "enabled",
    "showing",
    "visible",
    "multi-line",
    "active",
    "modal",
    "defunct",
    "indeterminate",
}


def describe(node: pyatspi.Accessible) -> str:
    states = sorted(s for s in (pyatspi.stateToString(x) for x in node.getState().getStates()) if s in KEPT_STATES)
    try:
        e = node.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
        box = f"({e.x},{e.y} {e.width}x{e.height})"
    except NotImplementedError:
        box = ""
    try:
        action = node.queryAction()
        actions = [action.getName(i) for i in range(action.nActions)]
    except NotImplementedError:
        actions = []
    attrs = {
        k: v for k, v in (a.split(":", 1) for a in node.getAttributes()) if k in ("tag", "xml-roles", "id", "class")
    }
    return f"{node.getRoleName()} {node.name!r} {box} {states} {actions} {attrs}"


def walk(node: pyatspi.Accessible, depth: int, limit: int) -> None:
    print("  " * depth + describe(node))
    if depth >= limit:
        return
    for child in node:
        if child is not None:
            walk(child, depth + 1, limit)


def main() -> None:
    limit = int(sys.argv[1]) if len(sys.argv) > 1 else 40
    for app in pyatspi.Registry.getDesktop(0):
        if app is not None:
            print(f"== {app.name} pid {app.get_process_id()}")
            walk(app, 0, limit)


if __name__ == "__main__":
    main()
