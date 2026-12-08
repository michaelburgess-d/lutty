"""Module entrypoint for `python3 -m Scripts.lutty_dev` or `python3 -m lutty_dev`."""

from __future__ import annotations

from .cli import main

if __name__ == "__main__":
    raise SystemExit(main())
