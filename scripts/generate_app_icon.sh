#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# The SVG is the logo geometry reference; the approved chrome reflections live
# in the RGBA design master. Both entry points regenerate from the same master.
exec python3 "$ROOT_DIR/scripts/generate_app_icon_from_design.py" "$@"
