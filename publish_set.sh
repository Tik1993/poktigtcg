#!/bin/bash
# Publish one or more sets end to end: local DB insert -> R2 images -> D1 data -> Worker deploy (once, at the end).
# Usage: ./publish_set.sh jp-jungle jp-fossil
# Run from the project root (poktig folder).
# Test the Worker first with: npx wrangler dev --remote
# Requires database/insert_set_db.py to take the set id as an argument (sys.argv[1]).
# Safe to re-run: INSERT OR IGNORE, R2 put overwrites.
# If any set fails its checks, the deploy is skipped and the failed sets are listed.

if [ $# -eq 0 ]; then
  echo "Usage: $0 <set_id> [set_id ...]  (e.g. $0 jp-jungle jp-fossil)"
  exit 1
fi

R2_URL="https://pub-43cfc6f7718b48c7bf40972935d96430.r2.dev"

publish_one() {
  local SET=$1
  echo "===== $SET ====="

  echo "== 1. Insert set into local DB =="
  python3 database/insert_set_db.py "$SET" || return 1
  local COUNT
  COUNT=$(sqlite3 poktig.db "SELECT count(*) FROM cards WHERE set_id='$SET';")
  echo "Local DB: $COUNT cards for $SET"
  if [ "$COUNT" = "0" ]; then
    echo "Insert failed for $SET."
    return 1
  fi

  echo "== 2. Upload images to R2 =="
  local f
  for f in "data/$SET/images/"*; do
    npx wrangler r2 object put "poktik-images/$SET/$(basename "$f")" --file "$f" --remote || return 1
  done

  echo "== Verify R2 =="
  local OK TOTAL
  OK=$(for f in "data/$SET/images/"*; do curl -s -o /dev/null -w "%{http_code}\n" "$R2_URL/$SET/$(basename "$f")"; done | grep -c 200 || true)
  TOTAL=$(ls "data/$SET/images" | wc -l | tr -d ' ')
  echo "R2: $OK/$TOTAL OK"
  if [ "$OK" != "$TOTAL" ]; then
    echo "R2 upload incomplete for $SET."
    return 1
  fi

  echo "== 3. Upload set data to D1 =="
  sqlite3 poktig.db -cmd ".mode insert sets" "SELECT * FROM sets WHERE set_id='$SET';" > "$SET.sql" || return 1
  sqlite3 poktig.db -cmd ".mode insert cards" "SELECT * FROM cards WHERE set_id='$SET';" >> "$SET.sql" || return 1
  sed -i '' 's/INSERT INTO/INSERT OR IGNORE INTO/g' "$SET.sql"
  npx wrangler d1 execute poktig --remote --file "$SET.sql" --yes || return 1

  echo "== Verify D1 =="
  npx wrangler d1 execute poktig --remote --command "SELECT count(*) FROM cards WHERE set_id='$SET';"
}

FAILED=()
for SET in "$@"; do
  if ! publish_one "$SET"; then
    FAILED=("${FAILED[@]}" "$SET")
  fi
done

if [ ${#FAILED[@]} -ne 0 ]; then
  echo "Failed sets: ${FAILED[*]} - skipping deploy. Fix and re-run (safe to re-run)."
  exit 1
fi

echo "== 4. Deploy Worker =="
npx wrangler deploy

for SET in "$@"; do
  echo "Done: https://poktik.poktiktcg.workers.dev/pokedex/$SET"
done
