#!/bin/bash
# Publish a set end to end: local DB insert -> R2 images -> D1 data -> Worker deploy.
# Usage: ./publish_set.sh jp-jungle
# Run from the project root (poktig folder).
# Test the Worker first with: npx wrangler dev --remote
# Requires database/insert_set_db.py to take the set id as an argument (sys.argv[1]).
# Safe to re-run: INSERT OR IGNORE, R2 put overwrites.
set -e

SET=$1
if [ -z "$SET" ]; then
  echo "Usage: $0 <set_id>  (e.g. $0 jp-jungle)"
  exit 1
fi

R2_URL="https://pub-43cfc6f7718b48c7bf40972935d96430.r2.dev"

echo "== 1. Insert set into local DB =="
python3 database/insert_set_db.py "$SET"
COUNT=$(sqlite3 poktig.db "SELECT count(*) FROM cards WHERE set_id='$SET';")
echo "Local DB: $COUNT cards for $SET"
if [ "$COUNT" = "0" ]; then
  echo "Insert failed, stopping."
  exit 1
fi

echo "== 2. Upload images to R2 =="
for f in "data/$SET/images/"*; do
  npx wrangler r2 object put "poktik-images/$SET/$(basename "$f")" --file "$f" --remote
done

echo "== Verify R2 =="
OK=$(for f in "data/$SET/images/"*; do curl -s -o /dev/null -w "%{http_code}\n" "$R2_URL/$SET/$(basename "$f")"; done | grep -c 200 || true)
TOTAL=$(ls "data/$SET/images" | wc -l | tr -d ' ')
echo "R2: $OK/$TOTAL OK"
if [ "$OK" != "$TOTAL" ]; then
  echo "R2 upload incomplete, stopping."
  exit 1
fi

echo "== 3. Upload set data to D1 =="
sqlite3 poktig.db -cmd ".mode insert sets" "SELECT * FROM sets WHERE set_id='$SET';" > "$SET.sql"
sqlite3 poktig.db -cmd ".mode insert cards" "SELECT * FROM cards WHERE set_id='$SET';" >> "$SET.sql"
sed -i '' 's/INSERT INTO/INSERT OR IGNORE INTO/g' "$SET.sql"
npx wrangler d1 execute poktig --remote --file "$SET.sql" --yes

echo "== Verify D1 =="
npx wrangler d1 execute poktig --remote --command "SELECT count(*) FROM cards WHERE set_id='$SET';"

echo "== 4. Deploy Worker =="
npx wrangler deploy

echo "Done: https://poktik.poktiktcg.workers.dev/pokedex/$SET"
