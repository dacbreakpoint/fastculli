#!/bin/bash
# Safety invariant 1: the app contains no call to any Immich delete, trash, archive, upload or
# album endpoint. Grep the shipping sources (App/ and Engine/, minus the test-support fake, which
# names these paths precisely so it can refuse them).
set -uo pipefail
cd "$(dirname "$0")/.."

pattern='/api/(albums|trash|assets/[^"]*/original|download/archive)|"DELETE"|httpMethod *= *"DELETE"|api/asset-files|api/assets/[^"]*/upload'
hits=$(grep -rnE "$pattern" App Engine --include='*.swift' | grep -v '^Engine/TestSupport/' || true)

if [ -n "$hits" ]; then
  echo "FORBIDDEN ENDPOINT REFERENCE FOUND:"
  echo "$hits"
  exit 1
fi
echo "ok: no delete / trash / archive / upload / album endpoint in App/ or Engine/"
