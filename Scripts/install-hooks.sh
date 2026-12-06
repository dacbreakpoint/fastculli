#!/bin/bash
# Point this clone's git hooks at .githooks/, so every commit is checked for secrets (gitleaks)
# and for forbidden Immich endpoints before it is made. Run once after cloning.
set -euo pipefail
cd "$(dirname "$0")/.."

git config core.hooksPath .githooks
chmod +x .githooks/*
echo "Git hooks installed from .githooks/."
command -v gitleaks >/dev/null 2>&1 || echo "Next: brew install gitleaks (the pre-commit hook needs it)."
