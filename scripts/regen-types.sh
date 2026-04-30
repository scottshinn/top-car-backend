#!/usr/bin/env bash
# Regenerate database.types.ts from the local Supabase schema.
# Run after every applied migration. Commit the regenerated file.
set -euo pipefail
supabase gen types typescript --local > database.types.ts
echo "Regenerated database.types.ts ($(wc -l < database.types.ts) lines)"
