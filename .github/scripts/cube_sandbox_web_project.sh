#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
# Turns the checkout's project.godot into the cube sandbox's web project before an export: drops the
# [autoload] and [editor_plugins] sections, since enabled plugins add their autoloads again when the
# editor starts. The V-Sekai autoloads need the whole client, which the CubeSandboxWeb pack leaves out;
# Godot has no feature override that removes an autoload, and reads no override.cfg from inside a pack
# started with --main-pack, as the web is. Run only in a throwaway checkout.
set -euo pipefail
awk '/^\[(autoload|editor_plugins)\]$/ { skip = 1; next } /^\[/ { skip = 0 } !skip' project.godot > project.godot.web
mv project.godot.web project.godot
if grep -Eq '^\[(autoload|editor_plugins)\]' project.godot; then
	echo "::error::project.godot still has an [autoload] or [editor_plugins] section"
	exit 1
fi
