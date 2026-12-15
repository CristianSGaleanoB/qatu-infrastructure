#!/usr/bin/env bash
# Purchase load test: seeds the catalogue and buyers, mints one Firebase custom
# token per buyer, runs checkout.js through run.sh (which samples the HPAs),
# checks the database against the k6 counters and writes rates.txt.
# Usage: checkout.sh <frontend-url> [results-dir]   (needs kubectl, jq, k6 and curl)
# Variables: FIREBASE_WEB_API_KEY (required), NAMESPACE (qatu), BUYERS (50),
#            FLASH_STOCK (200), PEAK_VISITORS (60), PEAK_BUYERS (30).
set -euo pipefail

base_url=${1:?Usage: checkout.sh <frontend-url> [results-dir]}
results=${2:-results/checkout}
ns=${NAMESPACE:-qatu}
buyers=${BUYERS:-50}
flash_stock=${FLASH_STOCK:-200}
here=$(cd "$(dirname "$0")" && pwd)
summary="$results/summary.json"
csv="$results/hpa.csv"
log="$results/run.log"

positive_integer() { [[ $2 =~ ^[1-9][0-9]{0,8}$ ]] || { echo "$1 must be a positive integer, got '$2'" >&2; exit 2; }; }
positive_integer BUYERS "$buyers"
positive_integer FLASH_STOCK "$flash_stock"
[ -z "${PEAK_VISITORS:-}" ] || positive_integer PEAK_VISITORS "$PEAK_VISITORS"
[ -z "${PEAK_BUYERS:-}" ] || positive_integer PEAK_BUYERS "$PEAK_BUYERS"
[ "$buyers" -le 1000 ] || { echo "BUYERS must be at most 1000" >&2; exit 2; }
: "${FIREBASE_WEB_API_KEY:?Set FIREBASE_WEB_API_KEY to the public Firebase web API key (VITE_FIREBASE_API_KEY of the frontend)}"
[[ $FIREBASE_WEB_API_KEY =~ ^[A-Za-z0-9_-]+$ ]] || { echo "FIREBASE_WEB_API_KEY has unexpected characters" >&2; exit 2; }

# The SQL files are read from stdin; the remaining arguments are psql options.
psql_db() {
  # shellcheck disable=SC2016 # expanded inside the db container
  kubectl -n "$ns" exec -i deploy/db -- sh -c \
    'psql -v ON_ERROR_STOP=1 -q -At -F, -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$@"' psql "$@"
}

# Runs inside the backend pod, which already holds the service account.
mint_tokens() {
  kubectl -n "$ns" exec -i deploy/backend -- env BUYERS="$buyers" node --input-type=module <<'NODE'
import fs from 'node:fs';
try {
  // firebase-admin is installed under /app; resolve it from there.
  process.chdir('/app');
  const { default: admin } = await import('firebase-admin');
  const json = process.env.GOOGLE_SERVICE_ACCOUNT_JSON || fs.readFileSync('/app/firebase-admin-sdk.json', 'utf8');
  admin.initializeApp({ credential: admin.credential.cert(JSON.parse(json)) });
  const uids = Array.from({ length: Number(process.env.BUYERS) }, (_, i) => `qatu-loadtest-buyer-${i + 1}`);
  const tokens = await Promise.all(uids.map((uid) => admin.auth().createCustomToken(uid)));
  process.stdout.write(JSON.stringify(tokens), () => process.exit(0));
} catch (err) {
  // Only the error type: the message could quote the credentials.
  process.stderr.write(`Could not mint custom tokens (${err && (err.code || err.name)})\n`);
  process.exit(1);
}
NODE
}

mkdir -p "$results"
echo "Checking that $base_url answers..."
curl -fsS --max-time 15 "$base_url/api/categories" > /dev/null || { echo "The frontend does not answer at $base_url" >&2; exit 1; }

# Tokens are credentials: a private temporary file outside the repository,
# removed on exit and never printed.
tokens_file=$(mktemp)
trap 'rm -f "$tokens_file"' EXIT
chmod 600 "$tokens_file"
echo "Minting $buyers custom tokens in the backend pod..."
mint_tokens > "$tokens_file"
jq -e --argjson n "$buyers" 'length == $n and all(type == "string")' "$tokens_file" >/dev/null ||
  { echo "The backend returned unexpected token data" >&2; exit 1; }

echo "Seeding the database ($buyers buyers, flash sale stock $flash_stock)..."
seeded=$(psql_db -v buyers="$buyers" -v flash_stock="$flash_stock" < "$here/seed.sql")
echo "Seeded ${seeded%,*} products and ${seeded#*,} buyers"

export FIREBASE_WEB_API_KEY LOAD_SCRIPT="$here/checkout.js" TOKENS_FILE="$tokens_file" SUMMARY_FILE="$summary"
run_status=0
bash "$here/run.sh" "$base_url" "$results" 2>&1 | tee "$log" || run_status=$?
echo "Load and HPA sampling finished (exit $run_status)"

failures=0
check() {
  local label=$1 actual=$2 expected=$3
  if [ "$actual" = "$expected" ]; then echo "OK: $label ($actual)"; else echo "FAIL: $label (found $actual, expected $expected)"; failures=$((failures + 1)); fi
}

metric() { jq -r --arg m "$1" --arg f "$2" '.metrics[$m].values[$f] // 0' "$summary"; }
fixed() { awk -v v="$1" 'BEGIN { printf "%.2f", v }'; }
percent() { awk -v v="$1" 'BEGIN { printf "%.2f %%", v * 100 }'; }

integrity() {
  [ -s "$summary" ] || { echo "FAIL: $summary was not written, so the database cannot be compared"; failures=$((failures + 1)); return; }
  local created unknown out_of_stock row products stored inconsistent negative flash_sold flash_left
  created=$(metric purchases_created count)
  unknown=$(metric purchases_unknown count)
  out_of_stock=$(metric purchases_out_of_stock count)
  row=$(psql_db -v flash_stock="$flash_stock" <<'SQL'
WITH seeded AS (
  SELECT p.id, p.stock, p.total_sales, p.slug = 'loadtest-flash-sale' AS flash,
         CASE WHEN p.slug = 'loadtest-flash-sale' THEN :flash_stock ELSE 1000000 END AS initial
  FROM products p
  JOIN stores s ON s.id = p.store_id
  JOIN users u ON u.id = s.seller_id
  WHERE u.iam_id LIKE 'qatu-loadtest-seller-%' AND u.email LIKE '%@loadtest.qatu.invalid'
), sold AS (
  SELECT pu.product_id, count(*) AS purchases, sum(pu.quantity) AS units
  FROM purchases pu JOIN seeded ON seeded.id = pu.product_id
  GROUP BY pu.product_id
)
SELECT count(*),
       coalesce(sum(sold.purchases), 0),
       count(*) FILTER (WHERE seeded.initial - seeded.stock <> coalesce(sold.units, 0)
                           OR seeded.total_sales <> coalesce(sold.units, 0)),
       count(*) FILTER (WHERE seeded.stock < 0),
       coalesce(sum(sold.units) FILTER (WHERE seeded.flash), 0),
       coalesce(sum(seeded.stock) FILTER (WHERE seeded.flash), -1)
FROM seeded LEFT JOIN sold ON sold.product_id = seeded.id;
SQL
  ) || { echo "FAIL: the integrity query did not run"; failures=$((failures + 1)); return; }
  IFS=, read -r products stored inconsistent negative flash_sold flash_left <<< "$row"

  echo "Integrity check"
  check "seeded products found" "$products" 401
  # A purchase whose answer never arrived (timeout, dropped connection) may or
  # may not be stored, so the count is only bounded when that happened.
  if [ "$unknown" -eq 0 ]; then check "purchases stored equal purchases_created" "$stored" "$created"
  elif [ "$stored" -ge "$created" ] && [ "$stored" -le $((created + unknown)) ]; then
    echo "OK: purchases stored ($stored) are between purchases_created ($created) and that plus $unknown unanswered purchases"
  else echo "FAIL: purchases stored ($stored) are outside $created to $((created + unknown))"; failures=$((failures + 1)); fi
  check "products where initial stock - stock differs from the units sold or from total_sales" "$inconsistent" 0
  check "products with negative stock" "$negative" 0
  if [ "$flash_sold" -le "$flash_stock" ]; then echo "OK: flash sale sold $flash_sold of $flash_stock units"
  else echo "FAIL: flash sale sold $flash_sold units but had $flash_stock"; failures=$((failures + 1)); fi
  if [ "$out_of_stock" -gt 0 ]; then check "flash sale stock after $out_of_stock out-of-stock answers" "$flash_left" 0; fi
}

# Seconds since the first HPA sample until the replicas of a service exceed its first reading.
first_scale_up() {
  awk -F, -v s="$1" '
    function sec(t, p) { split(t, p, ":"); return p[1] * 3600 + p[2] * 60 + p[3] }
    NR == 2 { t0 = sec($1) }
    $2 == s && !seen { base = $4; seen = 1 }
    $2 == s && seen && $4 > base && !found { d = sec($1) - t0; if (d < 0) d += 86400; print d; found = 1 }
    END { if (!found) print "never" }' "$csv"
}

peak_replicas() { awk -F, -v s="$1" '$2 == s && $4 > max { max = $4 } END { print max + 0 }' "$csv"; }

cooldown() {
  local end last
  if grep -q "did not return to the minimum" "$log"; then echo "not reached within the limit"; return; fi
  end=$(sed -n 's/^load finished at \([0-9:]*\) .*/\1/p' "$log" | tail -n 1)
  last=$(tail -n 1 "$csv" | cut -d, -f1)
  if [ -z "$end" ] || [ -z "$last" ]; then echo "unknown"; return; fi
  awk -v a="$end" -v b="$last" '
    function sec(t, p) { split(t, p, ":"); return p[1] * 3600 + p[2] * 60 + p[3] }
    BEGIN { d = sec(b) - sec(a); if (d < 0) d += 86400; print d " seconds" }'
}

report() {
  if [ ! -s "$summary" ] || [ ! -s "$csv" ]; then echo "No rates report: summary.json or hpa.csv is missing" >&2; return; fi
  {
    echo "Rates of the checkout load test"
    echo "Requests per second (application traffic): $(fixed "$(metric 'http_reqs{kind:app}' rate)")"
    echo "Purchases per second (201): $(fixed "$(metric purchases_created rate)")"
    echo "Failed request rate: $(percent "$(metric 'http_req_failed{kind:app}' rate)")"
    echo "Purchase failure rate: $(percent "$(metric purchase_failed rate)")"
    echo "Request latency p95 (ms): $(fixed "$(metric 'http_req_duration{kind:app}' 'p(95)')")"
    echo "Purchase latency p95 (ms): $(fixed "$(metric purchase_duration 'p(95)')")"
    for svc in backend frontend; do
      echo "Peak replicas of $svc: $(peak_replicas "$svc")"
    done
    for svc in backend frontend; do
      echo "Seconds until the first scale-up of $svc: $(first_scale_up "$svc")"
    done
    echo "Time from the end of the load until both HPAs returned to the minimum: $(cooldown)"
    echo "Rates come from summary.json. Times come from hpa.csv, sampled every 10 seconds, counted from the first sample (k6 start, which includes its setup)."
  } > "$results/rates.txt"
  cat "$results/rates.txt"
}

integrity
report

echo "Results in $results (the seeded data stays; remove it with the cleanup command)"
if [ "$failures" -ne 0 ] || [ "$run_status" -ne 0 ]; then
  echo "The checkout test failed: $failures integrity failures, load exit status $run_status" >&2
  exit 1
fi
echo "The checkout test passed."
